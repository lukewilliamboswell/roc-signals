(test "Table — a request whose key left and came back skips its reaction even with equal content"
  (setup (initial-location "/?n=3&draws=saves"))
  (steps
    ; Row 0 leaves the table and comes back as it was: a new row lifetime with
    ; a new entry serial, which issues 7 and 8, while the first row's 1 and 2
    ; are orphans carrying the removed row's stamp.
    (click (label "Remove 0"))
    (click (role button :name "Restore 0"))
    (expect-text (test-id "saves") "0=Task 0 1=Task 1 ")
    (expect-pending-effects 8)
    ; The old save's stamp no longer matches key 0's new entry serial, so it
    ; counts as delivered and skipped and writes nothing.
    (mark-metrics)
    (stub-http "save" :url "/save" :status 200 :body "ok")
    (run-effect 1)
    (expect-text (test-id "saved") "")
    (expect-metric-delta effects_delivered 1)
    (expect-metric-delta effects_skipped 1)
    (expect-metric-delta patches_emitted 0)
    ; The new row's own save answers normally.
    (stub-http "save new" :url "/save" :status 200 :body "ok")
    (run-effect 7)
    (expect-text (test-id "saved") "saved:Task 0 ")))
