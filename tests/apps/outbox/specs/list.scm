(test "Outbox — one post of a list asks for each thing in it, and each answer arrives with the whole list"
  (steps
    (fill (label "Note") "x")
    (click (role button :name "Send both"))
    (expect-pending-effects 2)
    (stub-http "second" :url "/notes/x2" :status 200 :body "2")
    (run-effect 2)
    (stub-http "first" :url "/notes/x" :status 200 :body "1")
    (run-effect 1)
    (expect-text (test-id "log") "x+x2:2 | x+x2:1")
  )
)
