## The engine scaling harness: mount an app-like program, click its controls
## through the host's driver, and measure one turn. Shared by the scaling
## gates' properties and the `EngineBench` workloads; not a fuzz target.
package [EngineTurn] { engine: "../../engine/main-fuzz.roc", pf: "../../platform/main-fuzz.roc", star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst" }
