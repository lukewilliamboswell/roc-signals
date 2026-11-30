(test "Opening, replacing and forgetting a document releases the cycle's handles"
  (setup
    (file "notes.txt" "text/plain" "original" :writable))
  (steps
    (click (role button :name "Open writable"))
    (answer-open 1 "notes.txt")
    (click (role button :name "Replace first"))
    (run-effect 2)
    (expect-text (test-id "picker-status") "replaced notes.txt")
    (expect-saved 1 "notes.txt" "edited")
    (click (role button :name "Forget opened files"))
    (expect-text (test-id "picker-files") "")))
