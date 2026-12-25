var passed = 0
func check(_ test: Bool, _ label: String) { precondition(test, label); passed += 1; print("PASS " + label) }
let text = "\\caption{Keep this caption}\n% TODO remove me\nText% author note\n\\% literal\n% !TEX program = xelatex\n\\begin{verbatim}\n% literal example\n\\end{verbatim}\n"
let stripped = try TeXSourceTools.removingAuthorNotes(text)
check(stripped.count == 2, "remove author notes only")
check(stripped.source.contains("\\caption{Keep this caption}"), "preserve figure captions")
check(stripped.source.contains("Text%\n"), "preserve inline TeX spacing marker")
check(stripped.source.contains("% !TEX program"), "preserve engine directive")
check(stripped.source.contains("% literal example"), "preserve verbatim")
check(stripped.source.contains("\\% literal"), "preserve escaped percent")
let full = NSRange(location: 0, length: 5)
let comment = EditorSourceEditing.toggleComment("a\n  b", selection: full)!
check(comment.text == "% a\n  % b", "comment preserves indentation")
let uncomment = EditorSourceEditing.toggleComment(comment.text, selection: NSRange(location: 0, length: (comment.text as NSString).length))!
check(uncomment.text == "a\n  b", "comment toggle round trip")
let indent = EditorSourceEditing.indent("one\ntwo\n", selection: NSRange(location: 0, length: 8), reverse: false)!
check(indent.text == "    one\n    two\n", "block indent")
check(EditorSourceEditing.indent(indent.text, selection: NSRange(location: 0, length: (indent.text as NSString).length), reverse: true)!.text == "one\ntwo\n", "block outdent")
check(EditorSourceEditing.indent("hello", selection: NSRange(location: 2, length: 0), reverse: false)!.text == "  ", "Tab advances to the next indent stop")
func newline(_ marked: String) -> MarkdownEditing.Change? {
    let source = marked.replacingOccurrences(of: "|", with: "")
    let caret = (marked as NSString).range(of: "|").location
    return EditorSourceEditing.newline(source, selection: NSRange(location: caret, length: 0))
}
for name in ["itemize", "enumerate", "description"] {
    check(newline("\\begin{\(name)}\n\t\\item Text 😀|\n\\end{\(name)}")?.text == "\n\t\\item ", "continue \(name) with existing indentation")
}
check(newline("    \\item |")?.range == NSRange(location: 4, length: 6), "empty item stops continuation")
check(newline("  \\item One| more")?.text == "\n  ", "splitting item text preserves indentation")
check(newline("    \\item[Label] text|")?.text == "\n    \\item ", "continue a labeled item")
check(newline("    % \\item ignored|")?.text == "\n    ", "commented items stay plain")
check(newline("\\begin{verbatim}\n\\item example|\n\\end{verbatim}") == nil, "literal items stay plain")
check(newline("  plain|")?.text == "\n  ", "ordinary line keeps indentation")
check(newline("\\begin{align*}| % note") == nil, "splitting before a comment stays native")
check(newline("  \\begin{enumerate}[label=\\alph*)]|\n  \\end{enumerate}")?.text == "\n      \\item ", "reuse the existing environment end")
check(newline("  \\begin{itemize}| \\end{itemize}")?.text == "\n      \\item \n  ", "split a paired list and align its end")
check(newline("  \\begin{align}|\n  % \\end{align}")?.text == "\n      \n  \\end{align}", "commented end does not close an environment")
check(newline("\\begin{itemize}|\n  \\begin{itemize}\n  \\end{itemize}\n\\end{itemize}")?.text == "\n    \\item ", "nested environment keeps matching end")
check(newline("\\begin{align}|\n" + String(repeating: "a", count: 9_000))?.text == "\n    ", "long file uses local indentation without guessing a closer")
let item = EditorCompletion.context("\\it", selection: NSRange(location: 3, length: 0), tex: true)!
check(item.items.first?.insertion == "\\item ", "item is first")
check(item.items.allSatisfy { !$0.label.contains("environment") }, "clear candidate labels")
check(EditorCompletion.context("\\begin{al", selection: NSRange(location: 9, length: 0), tex: true)?.items.first?.insertion == "align}\n    \n\\end{align}", "begin completion includes its matching end")
let bbl = "\\begin{thebibliography}{1}\\bibitem{x} Example.\\end{thebibliography}"
check(try TeXSourceTools.inlineBibliography("\\bibliographystyle{plain}\n\\bibliography{refs}", bbl: bbl).contains(bbl), "submission embedding remains supported")
print("Passed \(passed) responsive editor checks")
