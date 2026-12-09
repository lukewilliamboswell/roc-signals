(test "Store — a cell read at the root, five layers down and ten layers down wakes those three readers"
  (steps
    (expect-text (test-id "root-c7") "root-c7=0")
    ; Its three readers alone: with 256-cell read signatures (#331), cell 71
    ; (7 + 64) sits in cell word 1 and no longer shares cell 7's bit, so it is
    ; not evaluated: three evaluations, three texts.
    (mark-metrics)
    (click (role button :name "Bump c7"))
    (expect-metric-delta derived_calls_into_roc 3)
    (expect-metric-delta set_text 3)
    (expect-text (test-id "root-c7") "root-c7=1")
    (expect-text (test-id "mid-c7") "mid-c7=1")
    (expect-text (test-id "c7") "c7=1")
    (expect-text (test-id "c71") "c71=0")
  ))
