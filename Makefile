.PHONY: help pi cloud lint

help:
	@echo "make pi HOST=<name>  provision a Pi (not implemented yet)"
	@echo "make cloud           create the VPS, install and restore backup (not implemented yet)"
	@echo "make lint            run every pre-commit hook on all files"

pi:
	@test -n "$(HOST)" || (echo "usage: make pi HOST=<name>" && exit 2)
	@echo "pi provisioning not implemented yet" && exit 1

cloud:
	@echo "cloud provisioning not implemented yet" && exit 1

lint:
	pre-commit run --all-files
