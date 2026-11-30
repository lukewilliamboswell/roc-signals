app [main] { pf: platform "../../../platform/main.roc" }

import pf.Engine
import SelectionApp

## The selection test app: keyed selections read by the rows of a table
## view and of an `each`. `roc build --target=wasm32` gives the browser
## module and `roc build --target=x64musl` its native spec runner.
main : Engine.Program
main = SelectionApp.program

## Check that the default first page mounts while this app compiles.
mounted : U64
mounted = Engine.mounts(main)
