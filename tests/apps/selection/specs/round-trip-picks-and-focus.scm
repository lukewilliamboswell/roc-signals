(test "Selection — picks, a focus and a whole rewrite return the page to where it started"
  (steps
    (click (role button :name "Pick 3 and 5"))
    (click (role button :name "Focus 2"))
    (click (role button :name "Pick the first hundred"))
    (expect-attr (test-id "row-3") "class" "picked")
    (click (role button :name "Pick none"))
    (click (role button :name "Focus none"))
    (expect-attr (test-id "row-3") "class" "")
    (expect-attr (test-id "row-2") "data-focus" "")))
