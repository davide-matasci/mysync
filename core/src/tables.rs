//! Markdown tables, as far as an editor needs to know them.
//!
//! A table is stored the way it was typed, pipes and all, and nothing here
//! changes a note's text. This finds the tables in a note and says where their
//! cells are and how much room each needs for the columns to line up, so
//! that every app draws them alike.

use serde::Serialize;

/// One cell: the stretch between two pipes. Positions count UTF-16 units from
/// the start of the line, as editors do.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Cell {
    pub from: usize,
    pub to: usize,
    /// Where the cell's text is, without the spaces around it; where the
    /// cursor goes in an empty cell.
    pub text_from: usize,
    pub text_to: usize,
    /// How many characters of room to add after the cell so that the column
    /// is as wide as its widest cell.
    pub pad: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Table {
    /// The line the table starts on, counting from 0. Its rows are that line
    /// and the ones after it; the second is the line of dashes.
    pub line: usize,
    pub rows: Vec<Vec<Cell>>,
}

/// An empty row to type into.
pub fn empty_row(columns: usize) -> String {
    format!("|{}", "  |".repeat(columns.max(1)))
}

/// A new table: a heading row, the line of dashes and one row.
pub fn skeleton(columns: usize) -> String {
    let columns = columns.max(1);
    format!("{}\n|{}\n{}", empty_row(columns), " --- |".repeat(columns), empty_row(columns))
}

/// The tables in a note. Lines inside a fenced code block are not tables.
pub fn layout(text: &str) -> Vec<Table> {
    let lines: Vec<&str> = text.split('\n').map(|line| line.strip_suffix('\r').unwrap_or(line)).collect();
    let mut tables = Vec::new();
    let mut fence: Option<&str> = None;
    let mut at = 0;
    while at < lines.len() {
        let trimmed = lines[at].trim_start();
        if let Some(open) = fence {
            if trimmed.starts_with(open) {
                fence = None;
            }
            at += 1;
        } else if trimmed.starts_with("```") || trimmed.starts_with("~~~") {
            fence = Some(&trimmed[..3]);
            at += 1;
        } else if at + 1 < lines.len() && is_row(lines[at]) && is_dashes(lines[at + 1]) {
            let mut end = at + 2;
            while end < lines.len() && is_row(lines[end]) {
                end += 1;
            }
            let mut rows: Vec<Vec<Cell>> = lines[at..end].iter().map(|line| cells(line)).collect();
            let columns = rows.iter().map(Vec::len).max().unwrap_or(0);
            for column in 0..columns {
                let width = |cell: &Cell| cell.to - cell.from;
                let widest = rows.iter().filter_map(|row| row.get(column)).map(width).max().unwrap_or(0);
                for cell in rows.iter_mut().filter_map(|row| row.get_mut(column)) {
                    cell.pad = widest - width(cell);
                }
            }
            tables.push(Table { line: at, rows });
            at = end;
        } else {
            at += 1;
        }
    }
    tables
}

fn is_row(line: &str) -> bool {
    line.contains('|') && !line.trim().is_empty()
}

/// The line under the heading: only dashes, colons, pipes and spaces, with
/// at least one dash in every cell.
fn is_dashes(line: &str) -> bool {
    let line = line.trim();
    let inner = line.strip_prefix('|').unwrap_or(line);
    let inner = inner.strip_suffix('|').unwrap_or(inner);
    line.contains('|')
        && line.contains('-')
        && inner.split('|').all(|cell| {
            let cell = cell.trim();
            cell.contains('-') && cell.chars().all(|c| c == '-' || c == ':')
        })
}

/// The cells of a row. A pipe after a backslash is part of the text, and the
/// pipes at the two ends of the line only frame it.
fn cells(line: &str) -> Vec<Cell> {
    let units: Vec<u16> = line.encode_utf16().collect();
    let is = |at: usize, c: char| units[at] == c as u16;
    let space = |at: usize| is(at, ' ') || is(at, '\t');
    let mut pipes: Vec<usize> = (0..units.len()).filter(|&at| is(at, '|') && !(at > 0 && is(at - 1, '\\'))).collect();
    // A row need not start or end with a pipe.
    let mut starts = vec![];
    if pipes.first().is_none_or(|&first| !units[..first].iter().all(|&u| u == ' ' as u16 || u == '\t' as u16)) {
        starts.push(0);
    }
    let last_closes = pipes.last().is_some_and(|&last| (last + 1..units.len()).all(space));
    if !last_closes {
        pipes.push(units.len());
    }
    starts.extend(pipes.iter().map(|pipe| pipe + 1));
    starts
        .iter()
        .zip(pipes.iter().skip(if starts.first() == Some(&0) && !pipes.is_empty() && pipes[0] != 0 { 0 } else { 1 }))
        .filter(|(from, to)| from <= to)
        .map(|(&from, &to)| {
            let mut text_from = from;
            while text_from < to && space(text_from) {
                text_from += 1;
            }
            let mut text_to = to;
            while text_to > text_from && space(text_to - 1) {
                text_to -= 1;
            }
            if text_from == to {
                // An empty cell: the cursor sits after its first space.
                text_from = (from + 1).min(to);
                text_to = text_from;
            }
            Cell { from, to, text_from, text_to, pad: 0 }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn texts(line: &str) -> Vec<String> {
        let units: Vec<u16> = line.encode_utf16().collect();
        cells(line).iter().map(|cell| String::from_utf16(&units[cell.text_from..cell.text_to]).unwrap()).collect()
    }

    #[test]
    fn a_row_is_split_into_cells() {
        assert_eq!(texts("|  | service | backup |"), ["", "service", "backup"]);
        assert_eq!(texts("a | b"), ["a", "b"]);
        assert_eq!(texts("| a \\| b | c"), ["a \\| b", "c"]);
        assert_eq!(texts("  | è 🎵 | x |  "), ["è 🎵", "x"]);
        let row = cells("|  | ab |");
        assert_eq!((row[0].from, row[0].to, row[0].text_from), (1, 3, 2));
        assert_eq!((row[1].from, row[1].to, row[1].text_from, row[1].text_to), (4, 8, 5, 7));
    }

    #[test]
    fn columns_get_room_to_line_up() {
        let note = "intro\n\n|  | service | backup |\n| --- | --- | --- |\n| music | apple |  |\n| passwords | bitwarden (self-hosted) | proton (manual) |\n\nafter | not a table";
        let tables = layout(note);
        assert_eq!(tables.len(), 1);
        let table = &tables[0];
        assert_eq!((table.line, table.rows.len()), (2, 4));
        // Every row comes out the same width, column by column.
        for column in 0..3 {
            let widths: Vec<usize> =
                table.rows.iter().map(|row| row[column].to - row[column].from + row[column].pad).collect();
            assert!(widths.windows(2).all(|pair| pair[0] == pair[1]), "{widths:?}");
        }
        assert_eq!(table.rows[3][0].pad, 0);
        assert_eq!(table.rows[0][0].pad, " passwords ".len() - "  ".len());
    }

    #[test]
    fn what_is_not_a_table_is_left_alone() {
        assert!(layout("a | b\nno dashes here | x").is_empty());
        assert!(layout("```\n| a | b |\n| --- | --- |\n```").is_empty());
        assert!(layout("| a | b |\n| --- | text |").is_empty());
        assert_eq!(layout("| a |\n|:-:|\n\n| b |\n|---|").iter().map(|table| table.line).collect::<Vec<_>>(), [0, 3]);
        // Rows may be ragged; the cells that are there still line up.
        let ragged = layout("| a | b |\n| - | - |\n| longer |");
        assert_eq!((ragged[0].rows[2].len(), ragged[0].rows[0][0].pad), (1, 5));
    }

    #[test]
    fn new_rows_and_tables() {
        assert_eq!(empty_row(2), "|  |  |");
        assert_eq!(skeleton(2), "|  |  |\n| --- | --- |\n|  |  |");
        assert_eq!(layout(&skeleton(3))[0].rows.iter().map(Vec::len).collect::<Vec<_>>(), [3, 3, 3]);
    }
}
