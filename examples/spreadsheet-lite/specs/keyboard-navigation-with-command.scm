(test "Where the primary modifier is Meta, Command+Arrow jumps and Control+Arrow does not"
  (setup (primary-modifier meta))
  (steps
    (press (label "C2") "Meta+ArrowUp")
    (expect-focused (label "C1"))
    (press "Meta+ArrowDown")
    (expect-focused (label "C12"))
    (press "Control+ArrowUp")
    (expect-focused (label "C12"))))
