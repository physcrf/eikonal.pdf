# eikonal.pdf — 独立包测试入口。
#
# 统一契约（2026-12-01）：每个包仓库的 `make test` 跑 `tests/check-*.lisp`；
# 任何一个非零退出即失败。探针 dev/probes/check-package-repos.sh 按这个名字调。
SBCL ?= sbcl
NAME := pdf
VERSION := 1.0.0
SDL_VIDEODRIVER ?= offscreen
export SDL_VIDEODRIVER
TESTS := $(sort $(wildcard tests/check-*.lisp))

.PHONY: test clean dist

test:
	../eikonal/dev/run-package-tests.sh --repo . --sbcl "$(SBCL)" --mode files

clean:
	rm -rf dist _fasl

dist:
	rm -rf dist/$(NAME)-$(VERSION)
	mkdir -p dist/$(NAME)-$(VERSION)
	cp -R eikonal-package.sexp *.asd *.lisp README.md README.zh-CN.md LICENSE tests dist/$(NAME)-$(VERSION)/
