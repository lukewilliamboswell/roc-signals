(test "Read-only opens and denied write permission both deliver the chosen file"
  (setup
    (file "can-write.txt" "text/plain" "writable" :writable)
    (file "only-read.txt" "text/plain" "readonly" 2))
  (steps
    (click (role button :name "Open read"))
    (answer-open 1 "can-write.txt")
    (click (role button :name "Open writable"))
    (answer-open 2 "only-read.txt")
    (expect-text (test-id "picker-files") "can-write.txt read-only | only-read.txt read-only")
    (expect-targets 0)
    (expect-files 2)
    (click (role button :name "Open read"))
    (answer-open 3 cancel)
    (expect-text (test-id "picker-status") "canceled")))
