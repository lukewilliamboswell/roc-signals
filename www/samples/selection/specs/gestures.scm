; The search hides a selected row: the count of shown rows and Delete go by
; what the user sees. The gestures come as the text that a page would send.
(test "a search, a deletion and gestures"
  (steps
    (expect-visible (role button :name "Ada"))
    (fill (label "Gesture") "1 0 all")
    (expect-attr (test-id "contacts") "data-answer" "1")
    (expect-text (test-id "count") "2 selected")
    (expect-text (test-id "shown") "2 of them shown")
    (fill (label "Search") "Ada")
    (expect-text (test-id "count") "2 selected")
    (expect-text (test-id "shown") "1 of them shown")
    (click (role button :name "Delete"))
    (expect-text (test-id "count") "1 selected")
    (expect-text (test-id "shown") "0 of them shown")
    (fill (label "Search") "")
    (expect-absent (role button :name "Ada"))
    (expect-visible (role button :name "Ben"))
    (expect-text (test-id "shown") "1 of them shown")
    (fill (label "Gesture") "2 0 open")
    (expect-text (test-id "open") "Contact 3 is open")
    (fill (label "Gesture") "3 0 none")
    (expect-text (test-id "count") "0 selected")))
