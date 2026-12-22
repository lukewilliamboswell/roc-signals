(test "Ordered — a move within the window moves one row and creates, removes and evaluates none"
  (steps
    (expect-attr (test-id "rows") "data-count" "1000")
    (mark-metrics)
    (click (role button :name "Move 5 first"))
    (expect-text (test-id "rows") "Task 5Pick 5Task 0Pick 0Task 1Pick 1Task 2Pick 2Task 3Pick 3Task 4Pick 4Task 6Pick 6Task 7Pick 7Task 8Pick 8Task 9Pick 9")
    (expect-metric-delta rows_moved 1)
    (expect-metric-delta rows_created 0)
    (expect-metric-delta rows_removed 0)
    (expect-metric-delta rows_updated 0)
    (expect-metric-delta set_text 0)
    ; A move read from the table's neighbours: "Move 6 up" goes before 4.
    (mark-metrics)
    (click (role button :name "Move 6 up"))
    (expect-text (test-id "rows") "Task 5Pick 5Task 0Pick 0Task 1Pick 1Task 2Pick 2Task 3Pick 3Task 6Pick 6Task 4Pick 4Task 7Pick 7Task 8Pick 8Task 9Pick 9")
    (expect-metric-delta rows_moved 1)
    (expect-metric-delta rows_created 0)
    (expect-metric-delta rows_removed 0)
    ; A move after the window draws nothing. The one patch is the number that
    ; names the order, which the list's `ranges` sets on it.
    (mark-metrics)
    (click (role button :name "Move 900 last"))
    (expect-metric-delta patches_emitted 1)
    (expect-metric-delta rows_moved 0)
    (expect-metric-delta rows_created 0)
    (expect-metric-delta rows_removed 0)
    (expect-metric-delta set_text 0)
    (expect-metric-delta derived_calls_into_roc 1)
    ; A move to where the row already is writes nothing and wakes no one.
    (mark-metrics)
    (click (role button :name "Move 5 before 5"))
    (expect-metric-delta patches_emitted 0)
    (expect-metric-delta derived_calls_into_roc 0)))
