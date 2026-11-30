(test "A browser without in-place saving opens read-only and hands Save As to downloads"
  (setup
    (save-in-place false)
    (file "notes.txt" "text/plain" "original" :writable))
  (steps
    (click (role button :name "Open writable"))
    (answer-open 1 "notes.txt")
    (expect-text (test-id "picker-files") "notes.txt read-only")
    (expect-targets 0)
    (click (role button :name "Save as"))
    (answer-save-as 2 download)
    (expect-text (test-id "picker-status") "downloaded")
    (expect-downloads 1)
    (expect-download 1 "draft.txt" "new draft")))
