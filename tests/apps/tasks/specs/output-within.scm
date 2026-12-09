(test "Tasks — within its bound a job copies bytes into its builder"
  (setup
    (max-output-bytes 120)
    (file "thirty.txt" "text/plain" "012345678901234567890123456789"))
  (steps
    (choose-files (label "Upload") "thirty.txt")
    (click (role button :name "Overflow"))
    (run-effect 1)
    (expect-text (test-id "outcome") "built copies.txt:90:")
    (expect-files 2)
  )
)
