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
	@status=0; \
	for test in $(TESTS); do \
	  printf '==> %s\n' "$$test"; \
	  $(SBCL) --non-interactive --disable-debugger --load "$$test" || status=1; \
	done; \
	if [ $$status -eq 0 ]; then echo "==> 全部测试通过"; \
	else echo "==> 有测试失败"; fi; \
	exit $$status

docs:
	python3 tools/check-doc-links.py

clean:
	rm -rf dist _fasl
