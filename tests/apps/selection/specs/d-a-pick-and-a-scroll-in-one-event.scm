(test "Selection — a pick of a key the window brings in, and the scroll that brings it, change the rows drawn once"
  (steps
    (expect-visible (test-id "row-4"))
    (mark-metrics)
    (click (role button :name "Scroll and pick 12"))
    (expect-attr (test-id "row-12") "class" "picked")
    (expect-attr (test-id "row-5") "class" "")
    (expect-absent (test-id "row-4"))
    (expect-metric-delta rows_created 5)
    (expect-metric-delta rows_removed 5)
    (expect-metric-delta rows_moved 0)
    (expect-metric-delta rows_updated 0)))
