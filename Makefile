RUBY ?= ruby

.DEFAULT_GOAL := help
.PHONY: help check lint test

help: ## Show available targets (default)
	@echo 'Usage: make <target>'
	@awk -F ':.*## ' '/^[a-zA-Z0-9_-]+:.*## / {printf "  %-10s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

check: lint test ## Run lint and all tests

lint: ## Check workflows, Git whitespace and Ruby syntax
	actionlint
	git diff --check
	git diff --cached --check
	@for file in test/*.rb; do \
		echo "Checking $$file"; \
		$(RUBY) -c "$$file" || exit 1; \
	done

test: ## Run all Minitest suites
	$(RUBY) -e 'require_relative ARGV.shift until ARGV.empty?' test/test_*.rb
