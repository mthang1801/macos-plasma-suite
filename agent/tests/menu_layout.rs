//! From the bytes of a menu to the answers of the Python bridge, without a bus.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::collections::HashMap;

use common::menu::{FULL, Layout, body, find, golden, golden_names, layout};
use macosglass_agent::menu::layout::{find_settings, search, submenu, top_level};
use macosglass_agent::menu::wire::{MAX_NODES, Node, read};
use serde_json::Value as Json;
use zbus::zvariant::{Endian, Value};

fn node(menu: &Json, number: i64, depth: i32) -> Node {
    let item = find(&menu["tree"], number).expect("item");
    let bytes = body(Endian::Little, &layout(item, depth, None));
    let (revision, node) = read(&bytes, false).expect("read");
    assert_eq!(revision, 42);
    node
}

fn answer(menu: &Json, arguments: &[&str]) -> Option<Json> {
    match arguments {
        ["toplevel"] => Some(top_level(42, &node(menu, 0, 1))),
        ["submenu", number] => {
            let number = number.parse().unwrap();
            Some(submenu(42, number, &node(menu, number.into(), 2)))
        }
        ["search", query] => Some(search(&node(menu, 0, FULL), query, 12)),
        ["search", query, limit] => {
            let limit = limit.parse::<i64>().unwrap().max(0).try_into().unwrap();
            Some(search(&node(menu, 0, FULL), query, limit))
        }
        ["find-settings"] => Some(find_settings(&node(menu, 0, 2))),
        _ => None,
    }
}

#[test]
fn answers_are_those_of_python() {
    let mut compared = 0;
    for name in golden_names() {
        let recorded = golden(&name);
        for case in recorded["cases"].as_array().unwrap() {
            let arguments: Vec<&str> = case["arguments"]
                .as_array()
                .unwrap()
                .iter()
                .map(|a| a.as_str().unwrap())
                .collect();
            if case["answer"]["ok"] != true {
                continue;
            }
            if let Some(answer) = answer(&recorded["menu"], &arguments) {
                assert_eq!(answer, case["answer"], "{name} {arguments:?}");
                compared += 1;
            }
        }
    }
    assert!(compared > 45, "{compared}");
}

/// One item with a property of every type D-Bus has, and one after it.
fn every_type() -> Layout {
    let inner: Layout = (7, HashMap::from([("label".into(), "Seven".into())]), vec![]);
    let odd = HashMap::from([
        ("y".to_string(), Value::U8(1)),
        ("b".into(), Value::Bool(true)),
        ("n".into(), Value::I16(-2)),
        ("q".into(), Value::U16(2)),
        ("i".into(), Value::I32(-3)),
        ("u".into(), Value::U32(3)),
        ("x".into(), Value::I64(-4)),
        ("t".into(), Value::U64(4)),
        ("d".into(), Value::F64(0.5)),
        ("s".into(), Value::new("text")),
        ("g".into(), Value::new(zbus::zvariant::Signature::Str)),
        ("ay".into(), Value::new(vec![1_u8, 2, 3])),
        ("ax".into(), Value::new(vec![1_i64])),
        ("no ax".into(), Value::new(Vec::<i64>::new())),
        ("v".into(), Value::Value(Box::new(Value::new("inside")))),
        ("(ys)".into(), Value::new((1_u8, "s"))),
        (
            "a{sv}".into(),
            Value::new(HashMap::from([("k", Value::U8(9))])),
        ),
        ("label".into(), Value::new("Every type")),
    ]);
    (0, odd, vec![Value::new(inner)])
}

#[test]
fn skips_every_type_in_both_byte_orders() {
    for (endian, big) in [(Endian::Little, false), (Endian::Big, true)] {
        let (revision, node) = read(&body(endian, &every_type()), big).expect("read");
        assert_eq!((revision, node.id), (42, 0));
        assert_eq!(node.label, "Every type");
        assert_eq!(node.children[0].id, 7);
        assert_eq!(node.children[0].label, "Seven");
    }
}

#[test]
fn a_broken_answer_is_an_error_and_no_panic() {
    let whole = body(Endian::Little, &every_type());
    for end in 0..whole.len() {
        assert!(read(&whole[..end], false).is_err(), "cut at {end}");
    }
    for at in 0..whole.len() {
        for value in [0, 1, 0x7f, 0x80, 0xff, whole[at] ^ 1] {
            let mut changed = whole.clone();
            changed[at] = value;
            let _ = read(&changed, false);
            let _ = read(&changed, true);
        }
    }
}

#[test]
fn an_answer_with_too_many_items_is_an_error() {
    let items = |count: usize| -> Layout {
        let child = |id| Value::new((id, HashMap::<String, Value>::new(), Vec::<Value>::new()));
        (0, HashMap::new(), (1..count as i32).map(child).collect())
    };
    let enough = read(&body(Endian::Little, &items(MAX_NODES)), false).expect("read");
    assert_eq!(enough.1.children.len(), MAX_NODES - 1);
    assert!(read(&body(Endian::Little, &items(MAX_NODES + 1)), false).is_err());
}

/// The bytes of items, each the only child of the one before.
fn deep(levels: usize) -> Vec<u8> {
    const VARIANT: &[u8] = b"\x0a(ia{sv}av)\0";
    let mut inner = Vec::new();
    // From the inside out; each item begins at a multiple of 8.
    for level in 0..levels {
        let mut item = vec![0, 0, 0, 0];
        item.extend(0_u32.to_le_bytes()); // no properties
        // The array of children: its length, then the variant. 12 bytes of the
        // item and 12 of the signature lead to a multiple of 8.
        let children = if level == 0 {
            Vec::new()
        } else {
            [VARIANT, &inner].concat()
        };
        item.extend(u32::try_from(children.len()).unwrap().to_le_bytes());
        item.extend(children);
        inner = item;
    }
    [&42_u32.to_le_bytes()[..], &[0; 4], &inner].concat()
}

#[test]
fn an_answer_that_is_too_deep_is_an_error() {
    let (_, mut node) = read(&deep(20), false).expect("20 levels");
    for _ in 1..20 {
        node = node.children.remove(0);
    }
    assert!(node.children.is_empty());
    assert!(read(&deep(60), false).is_err());
    assert!(read(&deep(100_000), false).is_err());
}

/// A broken application must not make the search hold its label many times.
#[test]
fn a_long_label_is_cut_and_no_entry_is_lost() {
    let entry = |id: i32, label: String, children: Vec<Value<'static>>| -> Value<'static> {
        let label = HashMap::from([("label".to_string(), Value::new(label))]);
        Value::new((id, label, children))
    };
    let last = entry(3, "_Last".into(), vec![]);
    let children = vec![
        entry(1, "é".repeat(1000), vec![]),
        entry(2, format!("_{}", "é".repeat(100_000)), vec![last]),
    ];
    let root: Layout = (0, HashMap::new(), children);
    let (_, node) = read(&body(Endian::Little, &root), false).expect("read");
    assert_eq!(node.children[0].label, "é".repeat(1000));
    let long = &node.children[1];
    assert!(long.label.starts_with("éé") && long.label.ends_with('…'));
    assert!(long.label.chars().count() <= 1001);
    assert_eq!(long.children[0].label, "Last");
}
