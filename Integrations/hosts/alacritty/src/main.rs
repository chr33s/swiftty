//! Feeds each recorded guest transcript into `alacritty_terminal` (the
//! engine Zed's terminal uses) and compares scrollback plus screen with the
//! lines the Swiftty engine produced from the same bytes.
//!
//! usage: cargo run --release -- DIR
use alacritty_terminal::event::VoidListener;
use alacritty_terminal::grid::Dimensions;
use alacritty_terminal::index::{Column, Line};
use alacritty_terminal::term::cell::Flags;
use alacritty_terminal::term::test::TermSize;
use alacritty_terminal::term::{Config, Term};
use alacritty_terminal::vte::ansi::Processor;
use std::fs;
use std::path::Path;

fn trim(lines: Vec<String>) -> Vec<String> {
    let mut out: Vec<String> = lines.into_iter().map(|l| l.trim_end().to_string()).collect();
    while out.last().map_or(false, |l| l.is_empty()) {
        out.pop();
    }
    out
}

fn replay(dir: &Path, name: &str) -> bool {
    let bytes = fs::read(dir.join(format!("{name}.bin"))).expect("bin");
    let text = fs::read_to_string(dir.join(format!("{name}.lines"))).expect("lines");
    let mut parts = text.split('\n');
    let header = parts.next().unwrap();
    let (cols, rows) = header.split_once('x').unwrap();
    let (cols, rows): (usize, usize) = (cols.parse().unwrap(), rows.parse().unwrap());
    let expected = trim(parts.map(String::from).collect());

    let config = Config { scrolling_history: 100_000, ..Config::default() };
    let mut term = Term::new(config, &TermSize::new(cols, rows), VoidListener);
    let mut parser: Processor = Processor::new();
    parser.advance(&mut term, &bytes);

    let grid = term.grid();
    let mut got = Vec::new();
    let history = grid.history_size() as i32;
    for line in -history..grid.screen_lines() as i32 {
        let row = &grid[Line(line)];
        let mut s = String::new();
        for col in 0..cols {
            let cell = &row[Column(col)];
            if cell.flags.contains(Flags::WIDE_CHAR_SPACER) {
                continue;
            }
            s.push(cell.c);
            if let Some(zw) = cell.zerowidth() {
                s.extend(zw);
            }
        }
        got.push(s);
    }
    let got = trim(got);
    let diff = (0..got.len().max(expected.len())).find(|&i| got.get(i) != expected.get(i));
    match diff {
        None => {
            println!("PASS {name}: {} lines", got.len());
            true
        }
        Some(i) => {
            println!("FAIL {name}: first difference at line {i}");
            println!("  alacritty: {:?}", &got[i.min(got.len())..(i + 3).min(got.len())]);
            println!("  swiftty:   {:?}", &expected[i.min(expected.len())..(i + 3).min(expected.len())]);
            false
        }
    }
}

fn main() {
    let dir = std::env::args().nth(1).expect("usage: replay DIR");
    let dir = Path::new(&dir);
    let mut names: Vec<String> = fs::read_dir(dir)
        .expect("dir")
        .filter_map(|e| {
            let name = e.ok()?.file_name().into_string().ok()?;
            name.strip_suffix(".bin").map(String::from)
        })
        .collect();
    names.sort();
    let failed = names.iter().filter(|n| !replay(dir, n)).count();
    std::process::exit(if failed == 0 { 0 } else { 1 });
}
