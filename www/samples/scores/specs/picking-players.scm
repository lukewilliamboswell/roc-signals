(test "picking a player re-evaluates that player's drawn row and no other"
  (steps
    (click (role button :name "Pick players"))
    (expect-attr (test-id "pick-3") "class" "")
    ; One pick writes one key of the picks table: only Cy's row reads it.
    (mark-metrics)
    (click (role button :name "Pick Cy"))
    (expect-attr (test-id "pick-3") "class" "picked")
    (expect-attr (test-id "pick-1") "class" "")
    (expect-metric-delta patches_emitted 1)
    (expect-metric-delta-at-most derived_calls_into_roc 1)
    (expect-metric-delta rows_created 0)
    (expect-metric-delta rows_removed 0)
    ; Picking a second player leaves Cy's row alone, and picking Cy again
    ; puts that one row back.
    (mark-metrics)
    (click (role button :name "Pick Ada"))
    (click (role button :name "Pick Cy"))
    (expect-attr (test-id "pick-1") "class" "picked")
    (expect-attr (test-id "pick-3") "class" "")
    (expect-metric-delta patches_emitted 2)
    (expect-metric-delta-at-most derived_calls_into_roc 2)))
