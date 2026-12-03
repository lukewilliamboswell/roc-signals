(test "the primary shortcut is Control+K where the system's primary modifier is Control"
  (steps
  (expect-visible (text "Press Ctrl+K to reach the tab loop."))
  (expect-absent (text "Press ⌘K to reach the tab loop.") :never-drawn)
  (press (role button :name "Last") "Meta+k")
  (expect-focused (role button :name "Last"))
  (press "Control+k")
  (expect-focused (role button :name "First"))))
