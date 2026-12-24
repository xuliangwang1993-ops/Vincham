use std::io::{self, BufRead, Write};
use std::process::ExitCode;

use soundtitle_core::mcp_hub::McpHub;
use soundtitle_core::mcp_transport::handle_mcp_line;

fn main() -> ExitCode {
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut output = io::BufWriter::new(stdout.lock());
    let mut hub = McpHub::new();

    for line in stdin.lock().lines() {
        let line = match line {
            Ok(line) => line,
            Err(err) => {
                let _ = writeln!(
                    io::stderr(),
                    "soundtitle_mcp_hub: failed to read stdin: {err}"
                );
                return ExitCode::from(1);
            }
        };
        if line.trim().is_empty() {
            continue;
        }
        if let Some(response) = handle_mcp_line(&line, &mut hub) {
            if let Err(err) = writeln!(output, "{response}") {
                let _ = writeln!(
                    io::stderr(),
                    "soundtitle_mcp_hub: failed to write stdout: {err}"
                );
                return ExitCode::from(1);
            }
            if let Err(err) = output.flush() {
                let _ = writeln!(
                    io::stderr(),
                    "soundtitle_mcp_hub: failed to flush stdout: {err}"
                );
                return ExitCode::from(1);
            }
        }
    }

    if let Err(err) = output.flush() {
        let _ = writeln!(
            io::stderr(),
            "soundtitle_mcp_hub: failed to flush stdout: {err}"
        );
        return ExitCode::from(1);
    }
    ExitCode::SUCCESS
}
