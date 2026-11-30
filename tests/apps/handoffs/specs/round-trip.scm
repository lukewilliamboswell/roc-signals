(test "An empty launch settles and later links can repeat"
  (steps
    (expect-text (test-id "status") "No launch")
    (handoff-link deep "example:open?id=1")
    (mark-metrics)
    (handoff-link deep "example:open?id=2")
    (expect-text (test-id "status") "example:open?id=2")
    (handoff-link deep "example:open?id=1")
    (expect-text (test-id "status") "example:open?id=1")))
