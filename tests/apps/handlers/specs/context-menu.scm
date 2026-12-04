(test "A context menu reaches only the element's contextmenu handler, alone or inside a secondary press"
  (steps
    (context-menu (label "Menu target"))
    (expect-text (test-id "menu-events") "contextmenu;")
    (expect-no-focus)
    (context-menu (label "Own menu target"))
    (expect-text (test-id "menu-events") "contextmenu;own-menu;")
    (pointer-down (label "Menu target") :button secondary)
    (context-menu (label "Menu target"))
    (pointer-up (label "Menu target"))
    (expect-text (test-id "menu-events") "contextmenu;own-menu;pointerdown;mousedown;focus;contextmenu;pointerup;mouseup;auxclick;")))
