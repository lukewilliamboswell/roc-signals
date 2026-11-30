app [main] { pf: platform "../../../platform/main.roc" }

import pf.Engine
import OrderedApp

## The ordered test app: a list ordered by hand, filtered, with picked
## rows, drawn through an ordered view. `roc build --target=wasm32` gives
## the browser module and `roc build --target=x64musl` its native spec
## runner.
main : Engine.Program
main = OrderedApp.program

## Check that the default first page mounts while this app compiles.
mounted : U64
mounted = Engine.mounts(main)
