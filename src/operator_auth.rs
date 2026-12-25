//! Operator keys: an operator's computer holds an ed25519 key pair and signs the
//! login challenge; the controlled device accepts operators whose public keys
//! it lists. The secret key never leaves the operator's computer; on Windows it
//! is stored encrypted with DPAPI for the current user, so a copied key file
//! does not work on another computer or account.

use base::{config::keys, message_proto::*};
use hbb_common::{
    base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _},
    bail,
    config::Config,
    log,
    sodiumoxide::crypto::sign,
    ResultType,
};
use serde_derive::{Deserialize, Serialize};

const KEY_FILE: &str = "operator_key";
const KEY_FILE_VERSION: u8 = 1;
const REQUEST_CODE_PREFIX: &str = "PDOP1";
const LOGIN_CONTEXT: &[u8] = b"polydesk-operator-login-v1";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AuthMode {
    Off,
    KeyOrPassword,
    KeyOnly,
    KeyAndPassword,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OperatorEntry {
    pub name: String,
    pub pk: String,
    #[serde(default)]
    pub expires: String,
    #[serde(default = "default_true")]
    pub enabled: bool,
    // What this operator may do; missing fields mean allowed.
    #[serde(default = "default_true")]
    pub control: bool,
    #[serde(default = "default_true")]
    pub clipboard: bool,
    #[serde(default = "default_true")]
    pub file: bool,
    #[serde(default = "default_true")]
    pub tunnel: bool,
    #[serde(default = "default_true")]
    pub terminal: bool,
    // Administrator terminal without a Windows login: off unless granted.
    #[serde(default)]
    pub terminal_admin: bool,
}

fn default_true() -> bool {
    true
}

pub fn auth_mode() -> AuthMode {
    parse_mode(&Config::get_option(keys::OPTION_OPERATOR_AUTH_MODE))
}

fn parse_mode(v: &str) -> AuthMode {
    match v {
        "either" => AuthMode::KeyOrPassword,
        "key" => AuthMode::KeyOnly,
        "both" => AuthMode::KeyAndPassword,
        _ => AuthMode::Off,
    }
}

fn login_message(hash: &Hash, username: &str) -> Vec<u8> {
    let mut m = Vec::with_capacity(
        LOGIN_CONTEXT.len() + hash.salt.len() + hash.challenge.len() + username.len() + 3,
    );
    m.extend_from_slice(LOGIN_CONTEXT);
    m.push(0);
    m.extend_from_slice(hash.salt.as_bytes());
    m.push(0);
    m.extend_from_slice(hash.challenge.as_bytes());
    m.push(0);
    m.extend_from_slice(username.as_bytes());
    m
}

/// Short text shown on both sides so an administrator can compare keys.
pub fn fingerprint(pk: &[u8]) -> String {
    let s = URL_SAFE_NO_PAD.encode(pk);
    s.chars()
        .take(16)
        .collect::<Vec<_>>()
        .chunks(4)
        .map(|c| c.iter().collect::<String>())
        .collect::<Vec<_>>()
        .join("-")
}

// ---------- operator side ----------

fn key_path() -> std::path::PathBuf {
    Config::path(KEY_FILE)
}

fn load_secret_key() -> Option<sign::SecretKey> {
    let data = std::fs::read(key_path()).ok()?;
    if data.first() != Some(&KEY_FILE_VERSION) {
        log::warn!("Unsupported operator key file");
        return None;
    }
    let raw = match unprotect(&data[1..]) {
        Ok(raw) => raw,
        Err(e) => {
            log::warn!("Failed to unlock the operator key: {}", e);
            return None;
        }
    };
    sign::SecretKey::from_slice(&raw)
}

fn create_secret_key() -> ResultType<sign::SecretKey> {
    let (_, sk) = sign::gen_keypair();
    let mut data = vec![KEY_FILE_VERSION];
    data.extend(protect(&sk.0)?);
    let path = key_path();
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    write_private_file(&path, &data)?;
    Ok(sk)
}

#[cfg(unix)]
fn write_private_file(path: &std::path::Path, data: &[u8]) -> ResultType<()> {
    use std::{io::Write, os::unix::fs::OpenOptionsExt};
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(path)?;
    f.write_all(data)?;
    Ok(())
}

#[cfg(not(unix))]
fn write_private_file(path: &std::path::Path, data: &[u8]) -> ResultType<()> {
    std::fs::write(path, data)?;
    Ok(())
}

fn public_key_of(sk: &sign::SecretKey) -> sign::PublicKey {
    sk.public_key()
}

/// Fingerprint of this computer's operator key, or empty if it has none.
pub fn operator_key_fingerprint() -> String {
    load_secret_key()
        .map(|sk| fingerprint(&public_key_of(&sk).0))
        .unwrap_or_default()
}

pub fn operator_key_state() -> &'static str {
    if !key_path().exists() {
        ""
    } else if load_secret_key().is_some() {
        "ok"
    } else {
        "error"
    }
}

/// Request code the operator sends to a device administrator. Creates the key
/// on first use.
pub fn operator_request_code() -> ResultType<String> {
    let sk = match load_secret_key() {
        Some(sk) => sk,
        None => {
            if key_path().exists() {
                bail!("The operator key exists but cannot be unlocked on this computer");
            }
            create_secret_key()?
        }
    };
    let name = format!("{}@{}", crate::username(), crate::common::hostname());
    Ok(make_request_code(&public_key_of(&sk).0, &name))
}

fn make_request_code(pk: &[u8], name: &str) -> String {
    format!(
        "{}.{}.{}",
        REQUEST_CODE_PREFIX,
        URL_SAFE_NO_PAD.encode(pk),
        URL_SAFE_NO_PAD.encode(name.as_bytes())
    )
}

/// PolyDesk (No. 45): marks a key request inside the chat channel to the CM,
/// which shows a dialog instead of a chat line.
pub const CM_REQUEST_PREFIX: &str = "\u{1}polydesk-operator-request:";

/// Text for the CM, or None when the code is not a well-formed request code.
pub fn cm_request_text(code: &str) -> Option<String> {
    let parts: Vec<&str> = code.trim().split('.').collect();
    if parts.len() != 3 || parts[0] != REQUEST_CODE_PREFIX {
        return None;
    }
    let pk = URL_SAFE_NO_PAD.decode(parts[1]).ok()?;
    if pk.len() != sign::PUBLICKEYBYTES {
        return None;
    }
    URL_SAFE_NO_PAD.decode(parts[2]).ok()?;
    Some(format!("{}{}", CM_REQUEST_PREFIX, code.trim()))
}

/// Signature for the login request, if this computer has an operator key.
pub fn sign_login(hash: &Hash, username: &str) -> Option<OperatorAuth> {
    let sk = load_secret_key()?;
    let sig = sign::sign_detached(&login_message(hash, username), &sk);
    Some(OperatorAuth {
        public_key: public_key_of(&sk).0.to_vec().into(),
        signature: sig.to_bytes().to_vec().into(),
        ..Default::default()
    })
}

// ---------- controlled side ----------

fn operators() -> Vec<OperatorEntry> {
    let v = Config::get_option(keys::OPTION_OPERATOR_KEYS);
    if v.trim().is_empty() {
        return vec![];
    }
    serde_json::from_str(&v).unwrap_or_else(|e| {
        log::warn!("Invalid operator list: {}", e);
        vec![]
    })
}

fn today() -> String {
    chrono::Local::now().format("%Y-%m-%d").to_string()
}

/// The listed operator whose key signed this login, if any.
pub fn verify_login(auth: &OperatorAuth, hash: &Hash, username: &str) -> Option<OperatorEntry> {
    verify_with(&operators(), &today(), auth, hash, username)
}

fn verify_with(
    list: &[OperatorEntry],
    today: &str,
    auth: &OperatorAuth,
    hash: &Hash,
    username: &str,
) -> Option<OperatorEntry> {
    let pk = sign::PublicKey::from_slice(&auth.public_key)?;
    let sig = sign::Signature::from_bytes(&auth.signature).ok()?;
    let entry = list.iter().find(|e| {
        e.enabled
            && (e.expires.is_empty() || e.expires.as_str() >= today)
            && URL_SAFE_NO_PAD.decode(e.pk.trim()).ok().as_deref() == Some(&pk.0[..])
    })?;
    if sign::verify_detached(&sig, &login_message(hash, username), &pk) {
        Some(entry.clone())
    } else {
        None
    }
}

// ---------- key storage protection ----------

#[cfg(windows)]
const DPAPI_ENTROPY: &[u8] = b"PolyDesk operator key v1";

#[cfg(windows)]
fn dpapi(data: &[u8], protect: bool) -> ResultType<Vec<u8>> {
    use winapi::um::{
        dpapi::{CryptProtectData, CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN},
        winbase::LocalFree,
        wincrypt::DATA_BLOB,
    };
    let mut input = data.to_vec();
    let mut entropy = DPAPI_ENTROPY.to_vec();
    let mut in_blob = DATA_BLOB {
        cbData: input.len() as _,
        pbData: input.as_mut_ptr(),
    };
    let mut entropy_blob = DATA_BLOB {
        cbData: entropy.len() as _,
        pbData: entropy.as_mut_ptr(),
    };
    let mut out_blob = DATA_BLOB {
        cbData: 0,
        pbData: std::ptr::null_mut(),
    };
    let ok = unsafe {
        if protect {
            CryptProtectData(
                &mut in_blob,
                std::ptr::null(),
                &mut entropy_blob,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut out_blob,
            )
        } else {
            CryptUnprotectData(
                &mut in_blob,
                std::ptr::null_mut(),
                &mut entropy_blob,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut out_blob,
            )
        }
    };
    if ok == 0 || out_blob.pbData.is_null() {
        bail!("DPAPI error {}", std::io::Error::last_os_error());
    }
    let out = unsafe {
        let v = std::slice::from_raw_parts(out_blob.pbData, out_blob.cbData as usize).to_vec();
        LocalFree(out_blob.pbData as _);
        v
    };
    Ok(out)
}

#[cfg(windows)]
fn protect(data: &[u8]) -> ResultType<Vec<u8>> {
    dpapi(data, true)
}

#[cfg(windows)]
fn unprotect(data: &[u8]) -> ResultType<Vec<u8>> {
    dpapi(data, false)
}

// Other platforms keep the key in a file readable only by its owner.
#[cfg(not(windows))]
fn protect(data: &[u8]) -> ResultType<Vec<u8>> {
    Ok(data.to_vec())
}

#[cfg(not(windows))]
fn unprotect(data: &[u8]) -> ResultType<Vec<u8>> {
    Ok(data.to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hash() -> Hash {
        Hash {
            salt: "salt".to_owned(),
            challenge: "abc123".to_owned(),
            ..Default::default()
        }
    }

    fn signed(sk: &sign::SecretKey, pk: &sign::PublicKey, h: &Hash, user: &str) -> OperatorAuth {
        OperatorAuth {
            public_key: pk.0.to_vec().into(),
            signature: sign::sign_detached(&login_message(h, user), sk)
                .to_bytes()
                .to_vec()
                .into(),
            ..Default::default()
        }
    }

    fn entry(pk: &sign::PublicKey, expires: &str, enabled: bool) -> OperatorEntry {
        OperatorEntry {
            name: "op".to_owned(),
            pk: URL_SAFE_NO_PAD.encode(pk.0),
            expires: expires.to_owned(),
            enabled,
            control: true,
            clipboard: true,
            file: true,
            tunnel: true,
            terminal: true,
            terminal_admin: false,
        }
    }

    #[test]
    fn administrator_terminal_is_off_unless_granted() {
        let e: OperatorEntry = serde_json::from_str(r#"{"name":"a","pk":"x"}"#).unwrap();
        assert!(e.terminal && !e.terminal_admin);
    }

    #[test]
    fn listed_key_with_valid_signature_is_accepted() {
        let (pk, sk) = sign::gen_keypair();
        let auth = signed(&sk, &pk, &hash(), "123456789");
        let list = [entry(&pk, "", true)];
        assert_eq!(
            verify_with(&list, "2026-12-20", &auth, &hash(), "123456789").map(|e| e.name),
            Some("op".to_owned())
        );
    }

    #[test]
    fn unlisted_disabled_expired_or_replayed_keys_are_rejected() {
        let (pk, sk) = sign::gen_keypair();
        let (other_pk, _) = sign::gen_keypair();
        let auth = signed(&sk, &pk, &hash(), "123456789");
        let today = "2026-12-20";
        assert!(verify_with(&[entry(&other_pk, "", true)], today, &auth, &hash(), "123456789").is_none());
        assert!(verify_with(&[entry(&pk, "", false)], today, &auth, &hash(), "123456789").is_none());
        assert!(verify_with(&[entry(&pk, "2026-12-19", true)], today, &auth, &hash(), "123456789").is_none());
        assert!(verify_with(&[entry(&pk, "2026-12-20", true)], today, &auth, &hash(), "123456789").is_some());
        // Same signature for another challenge or another device does not verify.
        let mut other = hash();
        other.challenge = "zzz999".to_owned();
        assert!(verify_with(&[entry(&pk, "", true)], today, &auth, &other, "123456789").is_none());
        assert!(verify_with(&[entry(&pk, "", true)], today, &auth, &hash(), "987654321").is_none());
    }

    #[test]
    fn request_code_round_trips_and_modes_parse() {
        let (pk, _) = sign::gen_keypair();
        let code = make_request_code(&pk.0, "ivan@laptop");
        let parts: Vec<&str> = code.split('.').collect();
        assert_eq!(parts[0], REQUEST_CODE_PREFIX);
        assert_eq!(URL_SAFE_NO_PAD.decode(parts[1]).unwrap(), pk.0.to_vec());
        assert_eq!(URL_SAFE_NO_PAD.decode(parts[2]).unwrap(), b"ivan@laptop".to_vec());
        assert_eq!(parse_mode(""), AuthMode::Off);
        assert_eq!(parse_mode("either"), AuthMode::KeyOrPassword);
        assert_eq!(parse_mode("key"), AuthMode::KeyOnly);
        assert_eq!(parse_mode("both"), AuthMode::KeyAndPassword);
    }

    #[test]
    fn cm_request_text_accepts_only_request_codes() {
        let (pk, _) = sign::gen_keypair();
        let code = make_request_code(&pk.0, "ivan@laptop");
        assert_eq!(
            cm_request_text(&code),
            Some(format!("{}{}", CM_REQUEST_PREFIX, code))
        );
        assert_eq!(cm_request_text("hello"), None);
        assert_eq!(cm_request_text("PDOP1.abc.def"), None);
    }

    #[test]
    fn old_operator_lists_allow_everything() {
        let list: Vec<OperatorEntry> =
            serde_json::from_str(r#"[{"name":"op","pk":"x"},{"name":"b","pk":"y","file":false}]"#)
                .unwrap();
        assert!(list[0].enabled && list[0].control && list[0].file && list[0].tunnel);
        assert!(!list[1].file && list[1].clipboard && list[1].terminal);
    }
}
