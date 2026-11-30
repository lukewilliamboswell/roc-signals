(test "An oversized inline save is refused before it publishes an effect"
  (setup
    (max-save-bytes 2))
  (steps
    (mark-metrics)
    (click (role button :name "Save as"))
    (expect-text (test-id "picker-status") "TooLarge({ bytes: 9, limit: 2 })")
    (expect-metric-delta effects_issued 0)
    (expect-pending-effects 0)
    (expect-files 0)))
