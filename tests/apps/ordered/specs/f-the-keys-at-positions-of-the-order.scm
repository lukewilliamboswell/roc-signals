(test "Ordered — the view answers which tasks are at positions of its order, and refuses positions in an order it no longer has"
  (steps
    (expect-attr (test-id "rows") "data-order" "0")
    ; Two ranges, the second far outside the window. No row is touched.
    (mark-metrics)
    (fill (label "Ask") "0 2 2 900 3")
    (expect-text (test-id "asked") "Tasks 2 3, 900 901 902")
    (expect-metric-delta rows_created 0)
    (expect-metric-delta rows_moved 0)
    (expect-metric-delta rows_removed 0)
    (expect-metric-delta derived_calls_into_roc 1)
    ; Editing a row in its place keeps the order.
    (click (role button :name "Rename 3"))
    (expect-attr (test-id "rows") "data-order" "0")
    ; A move draws one row, and gives the order its next name.
    (mark-metrics)
    (click (role button :name "Move 900 last"))
    (expect-attr (test-id "rows") "data-order" "3")
    (expect-metric-delta patches_emitted 1)
    (expect-metric-delta rows_moved 0)
    ; Positions in the order before the move are refused.
    (fill (label "Ask") "0 900 1")
    (expect-text (test-id "asked") "Another order")
    (fill (label "Ask") "3 900 1 998 5")
    (expect-text (test-id "asked") "Tasks 901, 999 900")
    ; The positions are those of the rows the filter keeps.
    (click (role button :name "Active"))
    (expect-attr (test-id "rows") "data-order" "6")
    (fill (label "Ask") "6 2 2")
    (expect-text (test-id "asked") "Tasks 3 4")))
