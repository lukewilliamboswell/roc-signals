(test "The production score draws and updates from its Store"
  (steps
    (expect-text (test-id "count") "1")
    (expect-text (test-id "bonus") "4")
    (expect-text (test-id "score") "6")
    (click (test-id "add"))
    (click (test-id "boost"))
    (expect-text (test-id "count") "2")
    (expect-text (test-id "bonus") "5")
    (expect-text (test-id "score") "9")))
