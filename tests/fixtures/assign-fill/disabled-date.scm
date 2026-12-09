(test "Refuses disabled date input"
  (setup (initial-location "/#assign-fill"))
  (steps
    (fill (label "Disabled date") "2026-01-02")))
