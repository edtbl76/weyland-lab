// GENERATED from golden-paths-shared/rust/src/bin/v2smoke.rs by scripts/sync-golden-shared.sh: edit the source, not this copy.
//! The deep contract v2 smoke sequence, framework-neutral (B265; the Rust twin of v2_smoke.py and Go's v2smoke): it
//! starts the server given as its arguments, waits for /ready, then runs /hello, create -> get -> list -> 404 envelope
//! -> 422 envelope -> X-Request-ID echo. Std plus serde_json. Exit 0 every step held, 1 with the first failing step,
//! 2 usage. Built with the service (`cargo build --release` makes server and v2smoke); the image's .smoke runs it.
//!
//! SOURCE: golden-paths-shared/rust/. Each path holds a synced copy (scripts/sync-golden-shared.sh).

use serde_json::Value;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::process::{Child, Command, ExitCode};
use std::time::Duration;

struct Answer {
    status: u16,
    raw: String,
    rid: Option<String>,
}

impl Answer {
    fn json(&self) -> Value {
        serde_json::from_str(&self.raw).unwrap_or(Value::Null)
    }

    fn error_code(&self) -> String {
        self.json()["error"]["code"]
            .as_str()
            .unwrap_or_default()
            .to_string()
    }
}

fn port() -> String {
    std::env::var("PORT")
        .ok()
        .filter(|p| !p.is_empty())
        .unwrap_or_else(|| "8080".into())
}

/// One HTTP/1.1 request (connection: close), so no client crate is needed.
fn call(method: &str, path: &str, body: Option<&str>, rid: Option<&str>) -> Result<Answer, String> {
    let addr = format!("127.0.0.1:{}", port());
    let mut s = TcpStream::connect(&addr).map_err(|e| e.to_string())?;
    s.set_read_timeout(Some(Duration::from_secs(5)))
        .map_err(|e| e.to_string())?;
    let body = body.unwrap_or("");
    let rid = rid
        .map(|r| format!("x-request-id: {r}\r\n"))
        .unwrap_or_default();
    write!(s, "{method} {path} HTTP/1.1\r\nhost: {addr}\r\nconnection: close\r\ncontent-type: application/json\r\n\
               {rid}content-length: {}\r\n\r\n{body}", body.len())
    .map_err(|e| e.to_string())?;
    let mut buf = Vec::new();
    s.read_to_end(&mut buf).map_err(|e| e.to_string())?;
    let text = String::from_utf8_lossy(&buf).to_string();
    let (head, rest) = text.split_once("\r\n\r\n").ok_or("no HTTP response")?;
    let status = head
        .get(9..12)
        .and_then(|c| c.parse().ok())
        .ok_or("no status")?;
    let rid = head.lines().find_map(|l| {
        let (k, v) = l.split_once(':')?;
        k.eq_ignore_ascii_case("x-request-id")
            .then(|| v.trim().to_string())
    });
    let chunked = head
        .to_ascii_lowercase()
        .contains("transfer-encoding: chunked");
    Ok(Answer {
        status,
        raw: if chunked {
            dechunk(rest)
        } else {
            rest.to_string()
        }
        .trim()
        .to_string(),
        rid,
    })
}

/// A chunked body's data (some frameworks stream JSON that way).
fn dechunk(mut rest: &str) -> String {
    let mut out = String::new();
    while let Some((size, tail)) = rest.split_once("\r\n") {
        let Ok(n) = usize::from_str_radix(size.trim(), 16) else {
            break;
        };
        if n == 0 || tail.len() < n {
            break;
        }
        out.push_str(&tail[..n]);
        rest = tail[n..].trim_start_matches("\r\n");
    }
    out
}

fn sequence() -> Result<(), String> {
    let hello = call("GET", "/hello", None, None)?;
    if hello.status != 200 || hello.json()["message"] != "hello, weyland" {
        return Err(format!("/hello returned {} {}", hello.status, hello.raw));
    }
    let made = call(
        "POST",
        "/items",
        Some(r#"{"name":"smoke","tags":["v2"]}"#),
        None,
    )?;
    let id = made.json()["id"].as_i64().unwrap_or(0);
    if made.status != 201 || made.json()["name"] != "smoke" || id < 1 {
        return Err(format!("create returned {} {}", made.status, made.raw));
    }
    let got = call("GET", &format!("/items/{id}"), None, None)?;
    if got.status != 200 || got.json() != made.json() {
        return Err(format!("get returned {} {}", got.status, got.raw));
    }
    let page = call("GET", "/items?limit=100", None, None)?;
    let listed = page.json()["items"]
        .as_array()
        .is_some_and(|a| a.contains(&made.json()));
    if page.status != 200 || !listed {
        return Err(format!("list returned {} {}", page.status, page.raw));
    }
    let missing = call("GET", "/items/999999999", None, None)?;
    if missing.status != 404 || missing.error_code() != "not_found" {
        return Err(format!(
            "unknown item returned {} {}",
            missing.status, missing.raw
        ));
    }
    let invalid = call("POST", "/items", Some(r#"{"name":""}"#), None)?;
    if invalid.status != 422 || invalid.error_code() != "validation_failed" {
        return Err(format!(
            "invalid body returned {} {}",
            invalid.status, invalid.raw
        ));
    }
    let echoed = call("GET", "/health", None, Some("smoke-rid"))?;
    if echoed.rid.as_deref() != Some("smoke-rid") {
        return Err(format!(
            "X-Request-ID was not echoed (got {:?})",
            echoed.rid
        ));
    }
    Ok(())
}

/// Polls /ready for up to ~30 s; Ok once it answers 200.
fn wait_ready(server: &mut Child) -> Result<(), String> {
    for _ in 0..60 {
        if let Ok(Some(status)) = server.try_wait() {
            return Err(format!("server exited during startup ({status})"));
        }
        if call("GET", "/ready", None, None).is_ok_and(|a| a.status == 200) {
            return Ok(());
        }
        std::thread::sleep(Duration::from_millis(500));
    }
    Err("/ready never became ready".into())
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let Some((cmd, rest)) = args.split_first() else {
        eprintln!("usage: v2smoke <server command...>");
        return ExitCode::from(2);
    };
    let mut server = match Command::new(cmd).args(rest).spawn() {
        Ok(child) => child,
        Err(e) => {
            eprintln!("SMOKE FAIL: cannot start the server: {e}");
            return ExitCode::from(1);
        }
    };
    let result = wait_ready(&mut server).and_then(|_| sequence());
    let _ = server.kill();
    let _ = server.wait();
    match result {
        Ok(()) => {
            println!("SMOKE OK: image serves — /ready, /hello and the deep contract v2 sequence");
            ExitCode::SUCCESS
        }
        Err(problem) => {
            eprintln!("SMOKE FAIL: {problem}");
            ExitCode::from(1)
        }
    }
}
