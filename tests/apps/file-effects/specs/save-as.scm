(test "Save As answers with the new snapshot or cancellation"
  (steps
    (click (role button :name "Save as"))
    (answer-save-as 1 cancel)
    (expect-text (test-id "picker-status") "canceled")
    (click (role button :name "Save as"))
    (answer-save-as 2 "chosen.txt")
    (expect-text (test-id "picker-status") "saved chosen.txt")
    (expect-file "chosen.txt" "new draft")
    (expect-saved 1 "chosen.txt" "new draft")
    (expect-text (test-id "picker-files") "chosen.txt writable")
    (expect-targets 1)))
