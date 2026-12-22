#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	parser: "https://github.com/lukewilliamboswell/roc-parser/releases/download/8.0.0/QPjv6NUUjYwRwr35Xfj1pjfTLRMre7ZnWq2zyQpxs7M.tar.zst",
	roc: "0.1.0",
}

import cli.OsStr
import src/ApiDocs
import src/Checks
import src/Proc

## Build and audit the API reference without rebuilding site examples.
main! : List(OsStr) => Try({}, _)
main! = |_args| {
	o = Checks.options!({ filter: "*" })?
	site = ApiDocs.build!(o, "main")?
	Proc.note!("API documentation and member coverage passed: ${site}")
	Ok({})
}
