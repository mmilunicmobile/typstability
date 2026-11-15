use std::ops::Range;

use anyhow::Result;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use typst::syntax::{LinkedNode, SyntaxKind, highlight, parse};

#[derive(Deserialize)]
struct SyntaxRequest {
    source: String,
}

#[derive(Serialize)]
struct Style<'a> {
    start: usize,
    end: usize,
    tag: &'a str,
}

#[derive(Serialize)]
struct Fold {
    start: usize,
    end: usize,
}

#[derive(Serialize)]
struct EditorSyntax<'a> {
    styles: Vec<Style<'a>>,
    folds: Vec<Fold>,
}

pub(crate) fn call(request: Value) -> Result<Value> {
    let request: SyntaxRequest = serde_json::from_value(request)?;
    Ok(serde_json::to_value(analyze(&request.source))?)
}

fn analyze(source: &str) -> EditorSyntax<'static> {
    let tree = parse(source);
    let mut output = EditorSyntax {
        styles: Vec::new(),
        folds: Vec::new(),
    };
    let mut utf16 = vec![0; source.len() + 1];
    let mut offset = 0;
    for (byte, ch) in source.char_indices() {
        utf16[byte] = offset;
        offset += ch.len_utf16();
    }
    utf16[source.len()] = offset;
    collect(&LinkedNode::new(&tree), source, &utf16, &mut output);
    output
}

fn collect(node: &LinkedNode, source: &str, utf16: &[usize], output: &mut EditorSyntax<'static>) {
    let range = node.range();
    if !range.is_empty() {
        if let Some(tag) = highlight(node) {
            output.styles.push(Style {
                start: utf16[range.start],
                end: utf16[range.end],
                tag: tag.css_class(),
            });
        }
        if let Some(interior) = foldable(node, source) {
            output.folds.push(Fold {
                start: utf16[interior.start],
                end: utf16[interior.end],
            });
        }
    }
    for child in node.children() {
        collect(&child, source, utf16, output);
    }
}

fn foldable(node: &LinkedNode, source: &str) -> Option<Range<usize>> {
    use SyntaxKind::{
        Args, Array, CodeBlock, ContentBlock, Dict, Dollar, Equation, LeftBrace, LeftBracket,
        LeftParen, Params, Parenthesized, Raw, RawDelim, RightBrace, RightBracket, RightParen,
    };

    let (open, close) = match node.kind() {
        CodeBlock => (LeftBrace, RightBrace),
        ContentBlock => (LeftBracket, RightBracket),
        Parenthesized | Args | Array | Dict | Params => (LeftParen, RightParen),
        Raw => (RawDelim, RawDelim),
        Equation => (Dollar, Dollar),
        _ => return None,
    };
    let first = node.children().next()?;
    let last = node.children().next_back()?;
    if first.kind() != open || last.kind() != close {
        return None;
    }
    let range = first.range().end..last.range().start;
    let body = source.get(range.clone())?;
    (body.contains(['\n', '\r'])).then_some(range)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn highlights_and_folds_with_utf16_offsets() {
        let source = "😀 #let hi = [\n    Test\n]";
        let result = analyze(source);
        let characters = source.encode_utf16().collect::<Vec<_>>();
        let contents = |start, end| String::from_utf16(&characters[start..end]).unwrap();
        assert!(
            result
                .styles
                .iter()
                .any(|style| style.tag == "typ-key" && contents(style.start, style.end) == "let")
        );
        assert_eq!(result.folds.len(), 1);
        let fold = &result.folds[0];
        assert_eq!(contents(fold.start, fold.end), "\n    Test\n");
    }
}
