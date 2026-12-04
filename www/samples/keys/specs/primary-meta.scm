(test "the primary shortcut is Command+K where the system's primary modifier is Meta"
  (setup (primary-modifier meta))
  (steps
  (expect-visible (text "Press ⌘K to reach the tab loop."))
  (expect-absent (text "Press Ctrl+K to reach the tab loop.") :never-drawn)
  (press (role button :name "Last") "Control+k")
  (expect-focused (role button :name "Last"))
  (press "Meta+k")
  (expect-focused (role button :name "First"))))
