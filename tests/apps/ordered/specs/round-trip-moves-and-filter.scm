(test "Ordered — moves, an insert, a filter and their undoing return the page to where it started"
  (steps
    (click (role button :name "Move 5 first"))
    (click (role button :name "Undo"))
    (click (role button :name "Insert after 2"))
    (click (role button :name "Undo"))
    (click (role button :name "Active"))
    (click (role button :name "Pick 7"))
    (click (role button :name "Pick 7"))
    (click (role button :name "All"))
    (expect-attr (test-id "rows") "data-count" "1000")
    (expect-text (test-id "rows") "Task 0Pick 0Task 1Pick 1Task 2Pick 2Task 3Pick 3Task 4Pick 4Task 5Pick 5Task 6Pick 6Task 7Pick 7Task 8Pick 8Task 9Pick 9")))
