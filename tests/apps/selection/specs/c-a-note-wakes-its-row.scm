(test "Selection — a note written for one key re-evaluates that key's drawn row alone"
  (steps
    (mark-metrics)
    (click (role button :name "Note 4"))
    (expect-text (test-id "row-4") "Item 4notedPick 4")
    (expect-metric-delta derived_calls_into_roc 1)
    (expect-metric-delta set_text 1)
    (expect-metric-delta patches_emitted 1)))
