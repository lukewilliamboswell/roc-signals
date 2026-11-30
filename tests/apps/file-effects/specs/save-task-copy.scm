(test "A worker reads a writable snapshot as read-only and the result turn saves its output"
  (setup
    (file "notes.txt" "text/plain" "notes" :writable))
  (steps
    (click (role button :name "Open writable"))
    (answer-open 1 "notes.txt")
    (click (role button :name "Save worker copy"))
    (expect-pending-work "tests/file-effects/build-copy" 1)
    (run-effect 2)
    (run-effect 3)
    (expect-text (test-id "picker-status") "replaced notes.txt")
    (expect-file "notes.txt" "notes from worker")
    (expect-targets 1)
    (prompt-file "notes.txt")
    (click (role button :name "Save worker copy"))
    (run-effect 4)
    (run-effect 5)
    (expect-text (test-id "picker-status") "Denied(NoActivation)")
    (expect-file "notes.txt" "notes from worker")))
