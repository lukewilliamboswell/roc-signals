(test "Ordered — an insert within the window creates one row and removes the row it pushes out"
  (steps
    (expect-visible (test-id "row-9"))
    (mark-metrics)
    (click (role button :name "Insert after 2"))
    (expect-text (test-id "row-2000") "Task newPick 2000")
    (expect-absent (test-id "row-9"))
    (expect-attr (test-id "rows") "data-count" "1001")
    (expect-metric-delta rows_created 1)
    (expect-metric-delta rows_removed 1)
    (expect-metric-delta rows_moved 0)
    (expect-metric-delta rows_updated 0)))
