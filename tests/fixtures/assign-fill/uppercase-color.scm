(test "Refuses uppercase hex color"
  (setup (initial-location "/#assign-fill"))
  (steps
    (fill (label "Color") "#ABCDEF")))
