(test "Table — a request whose key came back with another row skips both reactions"
  (setup (initial-location "/?n=3&draws=saves"))
  (steps
    (click (label "Remove 0"))
    (click (role button :name "Restore 0 retitled"))
    (expect-text (test-id "saves") "0=Again 1=Task 1 ")
    (expect-pending-effects 8)
    ; Both old requests belong to the removed row's entry serial; neither runs
    ; against the newly inserted row.
    (mark-metrics)
    (stub-http "save" :url "/save" :status 200 :body "ok")
    (run-effect 1)
    (stub-http "read" :url "/read" :status 200 :body "ok")
    (run-effect 2)
    (expect-text (test-id "saved") "")
    (expect-metric-delta effects_delivered 2)
    (expect-metric-delta effects_skipped 2)
    ; The new row's own read answers normally.
    (stub-http "read new" :url "/read" :status 200 :body "ok")
    (run-effect 8)
    (expect-text (test-id "saved") "read:Again ")))
