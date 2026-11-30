(test "A selected copy source can become unreadable before the destination commits"
  (setup
    (file "source.txt" "text/plain" "original")
    (file "destination.txt" "text/plain" "untouched" :writable))
  (steps
    (click (role button :name "Open read"))
    (answer-open 1 "source.txt")
    (click (role button :name "Save copy"))
    (change-file "source.txt" "external edit")
    (answer-save-as 2 "destination.txt")
    (expect-text (test-id "picker-status") "Unreadable")
    (expect-file "source.txt" "external edit")
    (expect-file "destination.txt" "untouched")))
