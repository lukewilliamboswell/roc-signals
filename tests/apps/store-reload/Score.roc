import pf.Engine
import pf.Html

Score := [Scoreboard].{
	view : {
		count : Engine.Signal(ctx, Str),
		bonus : Engine.Signal(ctx, U32),
		result : Engine.Signal(ctx, Str),
		add : Engine.HandlerOf(ctx, Engine.Click),
		boost : Engine.HandlerOf(ctx, Engine.Click),
	} -> Engine.Elem(ctx)
	view = |{ count, bonus, result, add, boost }| Html.div(
		"score",
		[
			Html.p_s(count, [Engine.test_id("count")]),
			Html.p_s(bonus.map(U32.to_str), [Engine.test_id("bonus")]),
			Html.p_s(result, [Engine.test_id("score")]),
			Html.button("Add count", [Engine.test_id("add")], add),
			Html.button("Add bonus", [Engine.test_id("boost")], boost),
		],
	)

	before = Engine.store(Score.Scoreboard, Engine.Cells.map2(Engine.cell(1.U32), Engine.cell(4.U32), |count, bonus| { score: { amount: count }, bonus: { amount: bonus } }))

	after_rename = Engine.store(Score.Scoreboard, Engine.Cells.map2(Engine.cell(40.U32), Engine.cell(20.U32), |bonus, count| { score: { points: count }, bonus: { amount: bonus } }))

	number_view : {
		count : Engine.Cell(st, U32),
		bonus : Engine.Cell(st, U32),
		factor : U32,
	} -> Engine.Elem(Engine.StoreRoot(st))
	number_view = |{ count, bonus, factor }| Score.view({
		count: count.signal().map(U32.to_str),
		bonus: bonus.signal(),
		result: count.signal().map2(bonus.signal(), |value, extra| (value * factor + extra).to_str()),
		add: Engine.does([count.update(|value| value + 1)]),
		boost: Engine.does([bonus.update(|value| value + 1)]),
	})
}
