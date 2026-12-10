(test "Refuses off-step value when range step base falls back to value attribute"
  (setup (initial-location "/#assign-fill"))
  (steps
    (fill (label "Odd range") "4")))
