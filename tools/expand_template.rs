use std::collections::{HashMap, HashSet};
use std::{fs, io};

fn is_slot_name(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
}

fn next_slot(input: &str) -> Option<(&str, &str, &str, &str)> {
    let mut offset = 0;
    while let Some(rel) = input[offset..].find("{{") {
        let pos = offset + rel;
        let Some((inner, after_tag)) = input[pos + 2..].split_once("}}") else {
            return None;
        };
        let (name, fallback) = inner.split_once('|').unwrap_or((inner, ""));
        if is_slot_name(name) {
            return Some((&input[..pos], name, fallback, after_tag));
        }
        offset = pos + 2;
    }
    None
}

struct Slots(HashMap<String, String>);

impl Slots {
    fn parse_args(mut args: impl Iterator<Item = String>) -> Self {
        let mut slots = HashMap::new();
        while let Some(flag) = args.next() {
            match flag.as_str() {
                "--slot" => {
                    let pair = args.next().expect("missing value after --slot");
                    let (name, path) = pair
                        .split_once('=')
                        .expect("--slot expects <name>=<path>");
                    let content = fs::read_to_string(path)
                        .unwrap_or_else(|e| panic!("failed to read slot {name} ({path}): {e}"));
                    Self::append(&mut slots, name, content.trim_end());
                }
                "--text" => {
                    let pair = args.next().expect("missing value after --text");
                    let (name, value) = pair
                        .split_once('=')
                        .expect("--text expects <name>=<value>");
                    Self::append(&mut slots, name, value);
                }
                other => panic!("unexpected argument: {other}"),
            }
        }
        Self(slots)
    }

    fn append(slots: &mut HashMap<String, String>, name: &str, value: &str) {
        let entry = slots.entry(name.to_string()).or_default();
        if !entry.is_empty() && !value.is_empty() {
            entry.push('\n');
        }
        entry.push_str(value);
    }

    fn apply(&self, input: &str) -> String {
        let mut out = String::with_capacity(input.len());
        let mut used = HashSet::new();
        let mut rest = input;

        while let Some((before, name, fallback, after_tag)) = next_slot(rest) {
            let provided = self
                .0
                .get(name)
                .unwrap_or_else(|| panic!("unknown slot `{name}` (not declared in deps)"));
            used.insert(name);
            let replacement = if provided.is_empty() {
                fallback
            } else {
                provided.as_str()
            };

            if replacement.is_empty()
                && (before.is_empty() || before.ends_with('\n'))
                && after_tag.starts_with('\n')
            {
                out.push_str(before);
                rest = &after_tag[1..];
            } else {
                out.push_str(before);
                out.push_str(replacement);
                rest = after_tag;
            }
        }
        out.push_str(rest);

        for name in self.0.keys() {
            if !used.contains(name.as_str()) {
                panic!("unused slot `{name}` (no matching {{{{{name}}}}})");
            }
        }

        out
    }
}

fn main() -> io::Result<()> {
    let mut args = std::env::args().skip(1);
    let input_path = args
        .next()
        .expect("usage: expand_template <input> <output> [--slot name=path | --text name=value ...]");
    let output_path = args.next().expect("missing output path");
    let slots = Slots::parse_args(args);

    let input = fs::read_to_string(input_path)?;
    fs::write(output_path, slots.apply(&input))
}
