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

.PHONY: test docs clean

test:
	../eikonal/dev/run-package-tests.sh --repo . --sbcl "$(SBCL)" --mode files

docs:
	@test -f ../eikonal/tools/check-doc-links.py || \
	  { echo 'docs 需要同级 eikonal checkout'; exit 2; }
	python3 ../eikonal/tools/check-doc-links.py --root .

clean:
	rm -rf dist _fasl
