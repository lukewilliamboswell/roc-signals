(test "Plain Enter in a composer starts a new line at the end and sends nothing; Ctrl+Enter sends"
  (steps
    (fill (label "Composer") "hi")
    (press (label "Composer") "Enter")
    (expect-value (label "Composer") "hi\n")
    (expect-text (test-id "composer-sent") "")
    (fill (label "Composer") "one")
    (press (label "Composer") "Enter")
    (press "Enter")
    (expect-value (label "Composer") "one\n\n")
    (press "Control+Enter")
    (expect-value (label "Composer") "one\n\n")
    (expect-text (test-id "composer-sent") "[one\n\n]")
    ; Wherever a click leaves the caret, the line goes at the end.
    (blur (label "Composer"))
    (click (label "Composer"))
    (press "Enter")
    (expect-value (label "Composer") "one\n\n\n")))
