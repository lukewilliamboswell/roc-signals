(test "Refuses ISO week 53 in a 52-week year"
  (setup (initial-location "/#assign-fill"))
  (steps
    (fill (label "Week") "2025-W53")))
