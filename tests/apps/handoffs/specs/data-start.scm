(test "A read-only startup file selects its declared entry"
  (setup
    (file "plan.example" "application/example" "original")
    (start-handoff project data "plan.example"))
  (steps
    (expect-text (test-id "entry") "Opening project…")
    (expect-text (test-id "status") "plan.example read only")
    (expect-targets 0)
    (expect-files 1)))
