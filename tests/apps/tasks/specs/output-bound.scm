(test "Tasks — a builder over the job's output bound fails with a typed error, and nothing is delivered"
  (setup
    (max-output-bytes 80)
    (file "thirty.txt" "text/plain" "012345678901234567890123456789"))
  (steps
    (choose-files (label "Upload") "thirty.txt")
    (click (role button :name "Overflow"))
    (run-effect 1)
    ; 30 + 30 bytes fit (leaving 20 bytes for the typed TooLarge answer); the third append would make 90.
    (expect-text (test-id "outcome") "error TooLarge")
    (expect-text (test-id "built") "none")
    (expect-files 1)
  )
)
