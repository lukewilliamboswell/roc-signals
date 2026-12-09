(test "Refuses trailing zero seconds on datetime-local"
  (setup (initial-location "/#assign-fill"))
  (steps
    (fill (label "Local datetime") "2026-01-02T03:04:00")))
