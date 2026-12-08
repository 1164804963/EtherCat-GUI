use crate::esi::{Identity, Result};
use roxmltree::{Document, Node};
use serde::Serialize;

pub const SIZE: usize = 2048;
const CONFIG: usize = 14;
const SERIAL: std::ops::Range<usize> = 28..32;
const BOOT_MAILBOX: std::ops::Range<usize> = 40..48;

#[derive(Serialize)]
pub struct Preview {
    pub image: Vec<u8>,
    pub name: String,
    pub identity: Identity,
    pub revision_before: u32,
    pub serial: u32,
    pub changed_words: usize,
    pub first_changed_offsets: Vec<usize>,
}

fn word(image: &[u8], offset: usize) -> u16 {
    u16::from_le_bytes(image[offset..offset + 2].try_into().unwrap())
}

fn dword(image: &[u8], offset: usize) -> u32 {
    u32::from_le_bytes(image[offset..offset + 4].try_into().unwrap())
}

fn config_crc(bytes: &[u8]) -> u8 {
    bytes.iter().fold(0xff, |mut crc, &byte| {
        crc ^= byte;
        for _ in 0..8 { crc = if crc & 0x80 == 0 { crc << 1 } else { (crc << 1) ^ 0x07 }; }
        crc
    })
}

pub fn validate(image: &[u8]) -> Result<Identity> {
    if image.len() != SIZE || (usize::from(word(image, 124)) + 1) * 128 != SIZE {
        return Err("当前支持 2048 字节的 SII 镜像，且头部容量须一致。".into());
    }
    if image[CONFIG] != config_crc(&image[..CONFIG]) || image[CONFIG + 1] != 0 {
        return Err("SII 启动配置 CRC8 无效。".into());
    }
    if word(image, 126) != 1 { return Err("不支持该 SII 格式版本。".into()); }
    let mut offset = 128;
    while offset + 2 <= image.len() {
        if word(image, offset) == 0xffff {
            return Ok(Identity { vendor: dword(image,16), product: dword(image,20), revision: dword(image,24) });
        }
        if offset + 4 > image.len() { break; }
        offset += 4 + usize::from(word(image, offset + 2)) * 2;
    }
    Err("SII 类别长度越界或缺少结束标记。".into())
}

fn field<'a, 'i>(node: Node<'a, 'i>, name: &str) -> Result<Node<'a, 'i>> {
    node.children().find(|child| child.is_element() && child.tag_name().name() == name)
        .ok_or_else(|| format!("ESI 缺少 {name}。"))
}

fn number(text: &str) -> Result<u32> {
    let value = text.trim();
    value.strip_prefix("#x")
        .or_else(|| value.strip_prefix("#X"))
        .or_else(|| value.strip_prefix("0x"))
        .or_else(|| value.strip_prefix("0X"))
        .map_or_else(|| value.parse(), |hex| u32::from_str_radix(hex,16))
        .map_err(|_| format!("无效 ESI 数值 {value}。"))
}

fn hex_field(node: Node<'_, '_>, name: &str, size: usize) -> Result<Vec<u8>> {
    let text = field(node,name)?.text().unwrap_or_default();
    let hex: Vec<_> = text.bytes().filter(|byte| !byte.is_ascii_whitespace()).collect();
    if hex.len() != size * 2 || !hex.iter().all(u8::is_ascii_hexdigit) {
        return Err(format!("ESI {name} 必须包含 {size} 个十六进制字节。"));
    }
    hex.chunks_exact(2).map(|pair| {
        u8::from_str_radix(std::str::from_utf8(pair).unwrap(),16).map_err(|_| format!("无效 ESI {name}。"))
    }).collect()
}

pub fn preview_image(before: &[u8], mut image: Vec<u8>, name: String) -> Result<Preview> {
    let original = validate(before)?;
    let identity = validate(&image)?;
    if original.vendor != identity.vendor || original.product != identity.product {
        return Err("镜像的厂商 ID 或产品代码与当前从站不匹配。".into());
    }
    image[SERIAL].copy_from_slice(&before[SERIAL]);
    let changes: Vec<_> = before.chunks_exact(2).zip(image.chunks_exact(2)).enumerate()
        .filter_map(|(index,(a,b))| (a != b).then_some(index * 2)).collect();
    let changed_words = changes.len();
    let first_changed_offsets = changes.into_iter().take(12).collect();
    Ok(Preview { image, name, identity, revision_before: original.revision, serial: dword(before,28), changed_words, first_changed_offsets })
}

#[tauri::command]
pub fn sii_preview(before: Vec<u8>, xml: Option<String>, image: Option<Vec<u8>>) -> Result<Preview> {
    let identity = validate(&before)?;
    if let Some(image) = image { return preview_image(&before,image,"SII 二进制镜像".into()); }
    let xml = xml.ok_or("请选择 ESI XML 或 SII 镜像。")?;
    let doc = Document::parse(xml.trim_start_matches('\u{feff}')).map_err(|error| format!("ESI XML 解析失败。{error}"))?;
    let root = doc.root_element();
    let vendor = number(field(field(root,"Vendor")?,"Id")?.text().unwrap_or_default())?;
    if vendor != identity.vendor { return Err("ESI 厂商 ID 与当前从站不匹配。".into()); }
    let devices = field(field(root,"Descriptions")?,"Devices")?;
    let mut matches = devices.children().filter(|node| node.tag_name().name() == "Device").filter(|&device| {
        field(device,"Type").is_ok_and(|kind| {
            number(kind.attribute("ProductCode").unwrap_or_default()) == Ok(identity.product) &&
            number(kind.attribute("RevisionNo").unwrap_or_default()) == Ok(identity.revision)
        })
    });
    let device = matches.next().ok_or("ESI 中没有与从站产品代码和修订号一致的设备。")?;
    if matches.next().is_some() { return Err("ESI 中有多个相同身份的设备，无法唯一选择。".into()); }
    let eeprom = field(device,"Eeprom")?;
    if number(field(eeprom,"ByteSize")?.text().unwrap_or_default())? as usize != SIZE {
        return Err("ESI 中的 EEPROM 容量须为 2048 字节。".into());
    }
    let mut updated = before.clone();
    updated[..CONFIG].copy_from_slice(&hex_field(eeprom,"ConfigData",CONFIG)?);
    updated[CONFIG] = config_crc(&updated[..CONFIG]);
    updated[CONFIG + 1] = 0;
    if field(eeprom,"BootStrap").is_ok() {
        updated[BOOT_MAILBOX].copy_from_slice(&hex_field(eeprom,"BootStrap",8)?);
    }
    let name = field(device,"Name").ok().and_then(|node| node.text()).unwrap_or("ESI 启动配置");
    preview_image(&before,updated,name.into())
}

#[cfg(windows)]
#[tauri::command]
pub async fn save_sii_backup(image: Vec<u8>) -> Result<Option<String>> {
    validate(&image)?;
    let Some(file) = rfd::AsyncFileDialog::new().set_file_name("ethercat-sii-backup.bin")
        .add_filter("SII 镜像", &["bin"]).save_file().await else { return Ok(None); };
    let path = file.path().to_owned();
    tauri::async_runtime::spawn_blocking(move || {
        crate::foe::save_package(&path,&image).map_err(|error| format!("保存 SII 文件失败。{error}"))?;
        Ok(Some(path.display().to_string()))
    }).await.map_err(|error| error.to_string())?
}

#[cfg(not(windows))]
#[tauri::command]
pub async fn save_sii_backup() -> Result<Option<String>> { Err("保存 SII 文件需要 Windows。".into()) }

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn esi_updates_config_and_boot_mailboxes_while_preserving_categories() {
        let mut before = vec![0;SIZE];
        before[CONFIG] = config_crc(&before[..CONFIG]);
        before[16] = 1;
        before[20] = 2;
        before[24] = 3;
        before[28] = 42;
        before[124] = 15;
        before[126] = 1;
        before[128..134].copy_from_slice(&[10,0,1,0,0,0]);
        before[134..136].fill(255);
        let xml = "\u{feff}<EtherCATInfo><Vendor><Id>1</Id></Vendor><Descriptions><Devices><Device><Type ProductCode='#X02' RevisionNo='0X03'>Fixture</Type><Name>Fixture</Name><Eeprom><ByteSize>2048</ByteSize><ConfigData>800E00CC8813F000000000800000</ConfigData><BootStrap>0010800080108000</BootStrap></Eeprom></Device></Devices></Descriptions></EtherCATInfo>";
        let preview = sii_preview(before.clone(),Some(xml.into()),None).unwrap();
        assert_eq!(preview.serial,42);
        assert_eq!(&preview.image[40..48], &[0,16,128,0,128,16,128,0]);
        assert_eq!(&preview.image[48..],&before[48..]);
        assert_eq!(preview.image[14],0x22);
        assert!(preview.changed_words > 0);
        let mut wrong = preview.image;
        wrong[20] = 9;
        assert!(preview_image(&before,wrong,String::new()).is_err());
    }
}
