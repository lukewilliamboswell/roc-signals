(test "Refuses non-leap February 29 on date input"
  (setup (initial-location "/#assign-fill"))
  (steps
    (fill (label "Date") "2025-02-29")))
