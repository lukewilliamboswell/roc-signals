(test "A visit to a handoff entry still receives its empty initial turn"
  (setup (initial-location "/open/"))
  (steps
    (expect-text (test-id "entry") "Opening project…")
    (run-handoff-start)
    (expect-text (test-id "status") "No launch")))
