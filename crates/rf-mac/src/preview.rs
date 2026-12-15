//! Markdown, CSV, SQL and what an archive holds, as an HTML page for the preview pane. Quick Look shows Markdown as its source,
//! and its tables can only be magnified as a picture: a page wraps again when its text grows.

use std::io::Read;
use std::path::Path;

use crate::archive::{Archive, ArchiveError};

const MAX_MARKDOWN: u64 = 2 << 20;
const MAX_TABLE: u64 = 1 << 20;
const MAX_SQL: u64 = 512 << 10;
const MAX_ROWS: usize = 1000;
/// A compressed tar has no list of its files: all of it is decompressed to find them.
const MAX_STREAM: u64 = 200 << 20;
const MAX_IN_FOLDER: usize = 500;
const MAX_IN_ARCHIVE: usize = 5000;
/// Names come from the archive: a crafted one can nest without end.
const MAX_DEPTH: usize = 32;

const STYLE: &str = "
:root { color-scheme: light dark; --line: #d0d7de; --soft: #f3f5f7; --dim: #59636e; --link: #0969da; }
@media (prefers-color-scheme: dark) { :root { --line: #3d444d; --soft: #2a2d31; --dim: #9198a1; --link: #58a6ff; } }
body { font: 14px/1.55 -apple-system, sans-serif; margin: 16px; overflow-wrap: break-word; background: light-dark(#fff, #1e1e1e); color: light-dark(#1f2328, #e6e6e6); }
h1, h2 { border-bottom: 1px solid var(--line); padding-bottom: .25em; }
h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.3em 0 .6em; }
body > :first-child { margin-top: 0; }
a { color: var(--link); }
img, video { max-width: 100%; height: auto; }
code, pre { font-family: ui-monospace, Menlo, monospace; font-size: .9em; background: var(--soft); border-radius: 5px; }
code { padding: .15em .35em; }
pre { padding: 12px; overflow-x: auto; }
pre code { padding: 0; font-size: 1em; }
blockquote { margin: 1em 0; padding: 0 1em; border-left: 3px solid var(--line); color: var(--dim); }
hr { border: 0; border-top: 1px solid var(--line); }
li:has(> input[type=checkbox]), li:has(> p > input[type=checkbox]) { list-style: none; }
table { border-collapse: collapse; }
th, td { border: 1px solid var(--line); padding: .35em .7em; text-align: left; vertical-align: top; }
th { background: var(--soft); }
body.sheet { margin: 0; font-size: 13px; }
.sheet td, .sheet th { max-width: 28em; min-width: 2em; white-space: pre-wrap; }
.sheet thead th { position: sticky; top: 0; }
body.code { margin: 8px 12px 8px 0; font: 12px/1.5 ui-monospace, Menlo, monospace; counter-reset: line; tab-size: 4; }
.l { position: relative; min-height: 1.5em; padding-left: calc(4.5em + 4ch); text-indent: -4ch; white-space: pre-wrap; overflow-wrap: anywhere; }
.l::before { counter-increment: line; content: counter(line); position: absolute; left: 0; width: 3.5em; text-align: right; text-indent: 0; color: var(--dim); opacity: .7; }
.k { color: light-dark(#0033b3, #6cb2ff); font-weight: 600; }
.s { color: light-dark(#b3261e, #f0997b); }
.c { color: light-dark(#2e7d32, #7fb77e); font-style: italic; }
.n { color: light-dark(#1750eb, #b5cea8); }
.f { color: light-dark(#7a3e9d, #d2a8ff); }
.v { color: light-dark(#9a5b00, #e3b341); }
.q { color: light-dark(#00627a, #7fd1e0); }
body.archive { margin: 10px 12px; font-size: 13px; }
.archive .note { padding: 0 0 8px; }
.archive details > div { margin-left: 1.3em; }
.archive summary, .file { padding: .2em .3em; border-radius: 4px; }
.archive summary:hover, .file:hover { background: var(--soft); }
.file { display: flex; gap: 1em; margin-left: 1.1em; }
.file span:first-child { flex: 1; min-width: 0; }
.file span:last-child { color: var(--dim); white-space: nowrap; }
.note { padding: 8px 12px; color: var(--dim); }
";

/// The page for the Markdown, CSV, TSV or SQL file at `path`. None: another kind of file, unreadable
/// or too large, which is left to Quick Look. `cut_note` goes under a file that is not shown whole.
#[uniffi::export]
pub fn preview_page(path: String, cut_note: String) -> Option<String> {
    let path = Path::new(&path);
    let ext = path.extension()?.to_str()?.to_lowercase();
    match ext.as_str() {
        "md" | "markdown" | "mdown" | "mkd" => {
            let (bytes, cut) = read(path, MAX_MARKDOWN)?;
            if cut { return None }
            markdown_page(&rf_core::textload::detect_and_decode(&bytes).0)
        }
        "csv" | "tsv" => {
            let (bytes, cut) = read(path, MAX_TABLE)?;
            let text = rf_core::textload::detect_and_decode(&bytes).0;
            Some(table_page(&text, (ext == "tsv").then_some('\t'), cut, &cut_note))
        }
        "sql" => {
            let (bytes, cut) = read(path, MAX_SQL)?;
            let mut out = sql_lines(&rf_core::textload::detect_and_decode(&bytes).0);
            if cut { out.push_str(&format!("<p class=\"note\">{}</p>", escape(&cut_note))); }
            Some(page("code", &out))
        }
        _ => None,
    }
}

/// SQL as written, each line in an element of its own (numbered by the style sheet) and its
/// parts coloured. Not a parser: what it does not know stays plain.
fn sql_lines(text: &str) -> String {
    let text = text.replace("\r\n", "\n").replace('\r', "\n");
    let word = |c: char| c.is_alphanumeric() || matches!(c, '_' | '$' | '#' | '@');
    let mut out = String::from("<div class=\"l\">");
    let mut put = |class: &str, part: &str| {
        // a comment or a string may run over several lines
        for (i, line) in part.split('\n').enumerate() {
            if i > 0 { out.push_str("</div><div class=\"l\">"); }
            if class.is_empty() || line.is_empty() {
                out.push_str(&escape(line));
            } else {
                out.push_str(&format!("<span class=\"{class}\">{}</span>", escape(line)));
            }
        }
    };
    let mut rest = text.trim_end_matches('\n');
    let mut after_dot = false;
    while let Some(c) = rest.chars().next() {
        let second = rest[c.len_utf8()..].chars().next();
        let (class, len) = if rest.starts_with("--") {
            ("c", rest.find('\n').unwrap_or(rest.len()))
        } else if rest.starts_with("/*") {
            ("c", comment_len(rest))
        } else if c == '\'' {
            ("s", quoted_len(rest, '\''))
        } else if c == '"' || c == '`' {
            ("q", quoted_len(rest, c))
        } else if c == '[' && second.is_some_and(|s| s.is_alphabetic() || matches!(s, '_' | '#' | '@')) {
            ("q", quoted_len(rest, ']'))
        } else if c.is_ascii_digit() {
            ("n", rest.find(|c: char| !c.is_ascii_alphanumeric() && c != '.').unwrap_or(rest.len()))
        } else if word(c) {
            let len = rest.find(|c| !word(c)).unwrap_or(rest.len());
            let lower = rest[..len].to_lowercase();
            let class = if c == '@' {
                "v"
            } else if !after_dot && SQL_WORDS.binary_search(&lower.as_str()).is_ok() {
                "k"
            } else if rest[len..].starts_with('(') {
                "f"
            } else {
                ""
            };
            (class, len)
        } else {
            ("", c.len_utf8())
        };
        put(class, &rest[..len]);
        // "dbo.Order" names a table
        after_dot = c == '.';
        rest = &rest[len..];
    }
    out.push_str("</div>");
    out
}

/// The length of the quoted part `s` begins with; a doubled end mark is part of it.
fn quoted_len(s: &str, end: char) -> usize {
    let mut chars = s.char_indices().skip(1).peekable();
    while let Some((i, c)) = chars.next() {
        if c == end && chars.next_if(|(_, n)| *n == end).is_none() { return i + end.len_utf8(); }
    }
    s.len()
}

/// The length of the block comment `s` begins with. They nest in SQL Server and PostgreSQL.
fn comment_len(s: &str) -> usize {
    let (b, mut depth, mut i) = (s.as_bytes(), 0, 0);
    while i + 1 < b.len() {
        match &b[i..i + 2] {
            b"/*" => { depth += 1; i += 2 }
            b"*/" => {
                depth -= 1;
                i += 2;
                if depth == 0 { return i }
            }
            _ => i += 1,
        }
    }
    s.len()
}

/// Sorted, for a binary search. SQL Server's words and those PostgreSQL and MySQL add.
const SQL_WORDS: &[&str] = &[
    "add", "all", "alter", "and", "any", "apply", "as", "asc", "authorization", "backup", "begin", "between",
    "bigint", "binary", "bit", "bool", "boolean", "break", "bulk", "by", "cascade", "case", "cast", "catch", "char",
    "check", "checkpoint", "close", "clustered", "collate", "column", "commit", "constraint", "continue", "convert",
    "create", "cross", "cube", "current", "cursor", "database", "date", "datetime", "datetime2", "datetimeoffset",
    "dbcc", "deallocate", "decimal", "declare", "default", "delete", "deny", "desc", "disable", "distinct", "do",
    "drop", "dynamic", "else", "elsif", "enable", "end", "escape", "except", "exec", "execute", "exists", "explain",
    "false", "fast_forward", "fetch", "first", "float", "following", "for", "foreign", "from", "full", "function",
    "go", "goto", "grant", "group", "grouping", "having", "identity", "if", "ilike", "image", "in", "include",
    "index", "inner", "inout", "insert", "instead", "int", "integer", "intersect", "interval", "into", "is",
    "isolation", "join", "json", "jsonb", "key", "language", "last", "lateral", "left", "level", "like", "limit",
    "local", "lock", "loop", "materialized", "max_recursion", "maxdop", "merge", "money", "natural", "nchar", "next",
    "no", "nocheck", "nocount", "nolock", "nonclustered", "not", "ntext", "null", "nulls", "numeric", "nvarchar",
    "of", "off", "offset", "on", "only", "open", "option", "or", "order", "out", "outer", "output", "over",
    "partition", "percent", "pivot", "preceding", "primary", "print", "proc", "procedure", "raise", "raiserror",
    "range", "read", "readonly", "real", "recompile", "recursive", "references", "release", "replace", "restore",
    "restrict", "return", "returning", "returns", "revoke", "right", "rollback", "rollup", "row", "rows", "savepoint",
    "schema", "select", "sequence", "serial", "session", "set", "sets", "show", "smalldatetime", "smallint",
    "smallmoney", "some", "static", "statistics", "table", "tablesample", "temp", "temporary", "text", "then",
    "throw", "time", "timestamp", "tinyint", "to", "top", "tran", "transaction", "trigger", "true", "truncate", "try",
    "type", "unbounded", "union", "unique", "uniqueidentifier", "unpivot", "update", "use", "using", "uuid", "values",
    "varbinary", "varchar", "varying", "view", "waitfor", "when", "where", "while", "window", "with", "within",
    "without", "xml", "zone",
];

/// The sentences of an archive's page, in the app's language.
#[derive(uniffi::Record)]
pub struct ArchiveWords {
    /// "{count}" and "{size}" are filled in.
    pub summary: String,
    pub cut: String,
    pub locked: String,
    pub large: String,
}

/// What the archive at `path` holds, as folders that unfold. Nothing is written out. None: it
/// cannot be read. Blocks, for a compressed tar until all of it is decompressed.
#[uniffi::export]
pub fn preview_archive(path: String, words: ArchiveWords) -> Option<String> {
    let note = |text: &str| Some(page("archive", &format!("<p class=\"note\">{}</p>", escape(text))));
    let name = path.to_lowercase();
    let listed = [".zip", ".jar", ".apk", ".nupkg", ".vsix", ".7z", ".rar", ".iso", ".tar", ".gz", ".001", ".cbz", ".cbr", ".cb7", ".cbt"];
    let stream = name.contains(".tar") && !name.ends_with(".tar") || !listed.iter().any(|e| name.ends_with(e));
    if stream && std::fs::metadata(&path).ok()?.len() > MAX_STREAM {
        return note(&words.large);
    }
    match Archive::open(path, None) {
        Ok(archive) => Some(archive_page(&archive, &words)),
        Err(ArchiveError::PasswordNeeded) => note(&words.locked),
        Err(_) => None,
    }
}

fn archive_page(archive: &Archive, words: &ArchiveWords) -> String {
    let files = || archive.tree.values().flatten().filter(|e| !e.is_dir());
    let count = files().count();
    let size = files().fold(0u64, |n, e| n.saturating_add(e.size));
    let summary = words.summary.replace("{count}", &count.to_string()).replace("{size}", &rf_core::format::size(size));
    let mut out = format!("<p class=\"note\">{}</p>", escape(&summary));
    let mut left = MAX_IN_ARCHIVE;
    if archive_folder(archive, "", 0, count <= 100, &mut left, &mut out) {
        out.push_str(&format!("<p class=\"note\">{}</p>", escape(&words.cut)));
    }
    page("archive", &out)
}

/// Writes the folder `inner`, folders first. Whether something was left out.
fn archive_folder(archive: &Archive, inner: &str, depth: usize, open: bool, left: &mut usize, out: &mut String) -> bool {
    let Some(entries) = archive.tree.get(inner) else { return false };
    let mut entries: Vec<_> = entries.iter().collect();
    entries.sort_by_cached_key(|e| (!e.is_dir(), e.name.to_lowercase()));
    let mut cut = entries.len() > MAX_IN_FOLDER;
    // the one folder that holds everything is unfolded
    let open_here = open || (depth == 0 && entries.len() == 1);
    for e in entries.into_iter().take(MAX_IN_FOLDER) {
        if *left == 0 { return true }
        *left -= 1;
        let name = escape(&e.name);
        if !e.is_dir() {
            out.push_str(&format!("<div class=\"file\"><span>{name}</span><span>{}</span></div>", escape(&rf_core::format::size(e.size))));
            continue;
        }
        out.push_str(&format!("<details{}><summary>{name}</summary><div>", if open_here { " open" } else { "" }));
        if depth + 1 < MAX_DEPTH {
            let path = if inner.is_empty() { e.name.to_string() } else { format!("{inner}/{}", e.name) };
            cut |= archive_folder(archive, &path, depth + 1, open, left, out);
        } else {
            cut = true;
        }
        out.push_str("</div></details>");
    }
    cut
}

/// Up to `max` bytes of the file, and whether there is more.
fn read(path: &Path, max: u64) -> Option<(Vec<u8>, bool)> {
    let mut bytes = Vec::new();
    std::fs::File::open(path).ok()?.take(max + 1).read_to_end(&mut bytes).ok()?;
    let cut = bytes.len() as u64 > max;
    bytes.truncate(max as usize);
    Some((bytes, cut))
}

fn page(class: &str, body: &str) -> String {
    format!("<!doctype html><html><head><meta charset=\"utf-8\"><style>{STYLE}</style></head><body class=\"{class}\">{body}</body></html>")
}

fn markdown_page(text: &str) -> Option<String> {
    let mut options = markdown::Options::gfm();
    options.parse.constructs.frontmatter = true;
    // READMEs centre pictures and fold sections with HTML. The pane's web view runs no scripts.
    options.compile.allow_dangerous_html = true;
    Some(page("", &markdown::to_html_with_options(text, &options).ok()?))
}

fn table_page(text: &str, forced: Option<char>, cut: bool, cut_note: &str) -> String {
    let mut text = text;
    let mut sep = forced;
    // Excel's own first line, naming the separator
    if let Some(rest) = text.strip_prefix("sep=") {
        let mut chars = rest.chars();
        if let (Some(c), Some('\r' | '\n')) = (chars.next(), chars.next()) {
            sep = Some(c);
            text = rest[c.len_utf8()..].trim_start_matches(['\r', '\n']);
        }
    }
    let sep = sep.unwrap_or_else(|| guess_separator(text));
    let mut rows = split(text, sep, MAX_ROWS + 1);
    let more = cut || rows.len() > MAX_ROWS;
    // the file was cut inside its last record
    if cut && rows.len() <= MAX_ROWS && rows.len() > 1 { rows.pop(); }
    rows.truncate(MAX_ROWS);
    let columns = rows.iter().map(Vec::len).max().unwrap_or(0);
    let mut out = String::from("<table>");
    for (i, row) in rows.iter().enumerate() {
        let tag = if i == 0 { "th" } else { "td" };
        out.push_str(if i == 0 { "<thead><tr>" } else { "<tr>" });
        for c in 0..columns {
            let field = row.get(c).map(String::as_str).unwrap_or("");
            out.push_str(&format!("<{tag}>{}</{tag}>", escape(field)));
        }
        out.push_str(if i == 0 { "</tr></thead><tbody>" } else { "</tr>" });
    }
    out.push_str("</table>");
    if more { out.push_str(&format!("<p class=\"note\">{}</p>", escape(cut_note))); }
    page("sheet", &out)
}

fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

/// The separator that splits the first lines into the most, equally many fields (as rf-convert does).
fn guess_separator(text: &str) -> char {
    let mut best = (',', 0);
    for sep in [',', ';', '\t', '|'] {
        let rows = split(text, sep, 20);
        let first = rows.first().map_or(0, Vec::len);
        let score = if first > 1 { first * rows.iter().filter(|r| r.len() == first).count() } else { 0 };
        if score > best.1 { best = (sep, score); }
    }
    best.0
}

/// The first `limit` records. Quoted fields may hold the separator, line breaks and doubled quotes.
fn split(text: &str, sep: char, limit: usize) -> Vec<Vec<String>> {
    let (mut rows, mut row, mut field) = (Vec::new(), Vec::new(), String::new());
    let mut quoted = false;
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        if quoted {
            if c != '"' {
                field.push(c);
            } else if chars.next_if_eq(&'"').is_some() {
                field.push('"');
            } else {
                quoted = false;
            }
        } else if c == '"' && field.is_empty() {
            quoted = true;
        } else if c == sep {
            row.push(std::mem::take(&mut field));
        } else if c == '\r' || c == '\n' {
            if c == '\r' { chars.next_if_eq(&'\n'); }
            row.push(std::mem::take(&mut field));
            rows.push(std::mem::take(&mut row));
            if rows.len() == limit { return rows; }
        } else {
            field.push(c);
        }
    }
    if !field.is_empty() || !row.is_empty() {
        row.push(field);
        rows.push(row);
    }
    rows
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn markdown_is_formatted_with_tables_tasks_and_html() {
        let html = markdown_page("---\ntitle: x\n---\n# Head\n\n- [x] done\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n<p align=\"center\">mid</p>\n").unwrap();
        for part in ["<h1>Head</h1>", "type=\"checkbox\"", "<td>1</td>", "<p align=\"center\">mid</p>"] {
            assert!(html.contains(part), "{part} in {html}");
        }
        assert!(!html.contains("title: x"));
    }

    #[test]
    fn sql_is_coloured_and_keeps_its_text() {
        assert!(SQL_WORDS.is_sorted());
        let sql = "/* a /* b */\nc */ select COUNT(*), N'it''s -- <x>' from dbo.[Sak Nr] -- é\nwhere dbo.Order = @id and n > 12.5;\n\n\tend";
        let html = sql_lines(sql);
        for part in [
            "<span class=\"c\">/* a /* b */</span></div><div class=\"l\"><span class=\"c\">c */</span>", "<span class=\"k\">select</span>",
            "<span class=\"f\">COUNT</span>", "<span class=\"s\">'it''s -- &lt;x&gt;'</span>", "<span class=\"q\">[Sak Nr]</span>",
            "<span class=\"c\">-- é</span>", "dbo.Order", "<span class=\"v\">@id</span>", "<span class=\"n\">12.5</span>",
        ] {
            assert!(html.contains(part), "{part} in {html}");
        }
        // without the tags it is the same text
        let mut plain = String::new();
        let mut tag = false;
        for c in html.replace("</div><div class=\"l\">", "\n").chars() {
            match c { '<' => tag = true, '>' => tag = false, c if !tag => plain.push(c), _ => {} }
        }
        assert_eq!(plain.replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&"), sql);
        // unfinished parts run to the end
        for open in ["'abc", "/* abc", "[abc", "\"é", "-", ""] { sql_lines(open); }
    }

    fn zip_page(name: &str, files: &[&str]) -> String {
        use std::io::Write;
        let path = std::env::temp_dir().join(format!("rf-mac-preview-{}-{name}.zip", std::process::id()));
        let mut z = zip::ZipWriter::new(std::fs::File::create(&path).unwrap());
        for f in files {
            z.start_file(*f, zip::write::SimpleFileOptions::default()).unwrap();
            z.write_all(b"12345").unwrap();
        }
        z.finish().unwrap();
        let words = ArchiveWords { summary: "{count} files, {size}".into(), cut: "CUT".into(), locked: "LOCKED".into(), large: "LARGE".into() };
        let html = preview_archive(path.display().to_string(), words).unwrap();
        std::fs::remove_file(path).unwrap();
        html
    }

    #[test]
    fn an_archive_shows_its_folders_and_files() {
        let html = zip_page("tree", &["z.txt", "docs/deep/<i>.txt"]);
        assert!(html.contains("2 files, 10 "), "{html}");
        assert!(html.contains("<summary>docs</summary><div><details open><summary>deep</summary><div><div class=\"file\"><span>&lt;i&gt;.txt</span>"), "{html}");
        assert!(html.find("docs").unwrap() < html.find("z.txt").unwrap());
        assert!(!html.contains("CUT"));
    }

    #[test]
    fn a_crafted_archive_is_cut() {
        let deep = format!("{}x.txt", "d/".repeat(200));
        let html = zip_page("deep", &[&deep]);
        assert_eq!(html.matches("<details").count(), MAX_DEPTH);
        assert!(html.contains("CUT"));
        let many: Vec<String> = (0..MAX_IN_FOLDER + 1).map(|i| format!("{i}.txt")).collect();
        let html = zip_page("many", &many.iter().map(String::as_str).collect::<Vec<_>>());
        assert_eq!(html.matches("class=\"file\"").count(), MAX_IN_FOLDER);
        assert!(html.contains("CUT"));
    }

    #[test]
    fn tables_find_their_separator_and_keep_quoted_fields() {
        let html = table_page("Vare;Pris\r\n\"Penn; \"\"blå\"\"\";12,50\r\n<b>;3,00\r\n", None, false, "cut");
        for part in ["<th>Vare</th><th>Pris</th>", "<td>Penn; \"blå\"</td><td>12,50</td>", "<td>&lt;b&gt;</td>"] {
            assert!(html.contains(part), "{part} in {html}");
        }
        assert!(!html.contains("cut"));
        assert!(table_page("sep=|\na|b,c\n", None, false, "").contains("<th>a</th><th>b,c</th>"));
    }

    #[test]
    fn long_tables_say_that_they_are_cut() {
        let html = table_page(&"a,b\n".repeat(MAX_ROWS + 5), None, false, "only the start");
        assert_eq!(html.matches("<tr>").count(), MAX_ROWS);
        assert!(html.contains("only the start"));
    }
}
