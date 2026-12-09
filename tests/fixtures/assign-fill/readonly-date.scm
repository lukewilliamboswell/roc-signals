(test "Refuses read-only date input"
  (setup (initial-location "/#assign-fill"))
  (steps
    (fill (label "Read-only date") "2026-01-02")))
