(test "Refuses space separator on datetime-local"
  (setup (initial-location "/#assign-fill"))
  (steps
    (fill (label "Local datetime") "2026-01-02 03:04")))
