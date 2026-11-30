(test "Ordered — a write of a drawn row's value re-evaluates that row alone, with no structural command"
  (steps
    (mark-metrics)
    (click (role button :name "Rename 3"))
    (expect-text (test-id "row-3") "Task threePick 3")
    (expect-metric-delta rows_updated 1)
    (expect-metric-delta set_text 1)
    (expect-metric-delta patches_emitted 1)
    (expect-metric-delta rows_created 0)
    (expect-metric-delta rows_removed 0)
    (expect-metric-delta rows_moved 0)))
