.PHONY: help pi cloud lint

help:
	@echo "make pi HOST=<name> [VERSION=hub-vX.Y.Z]  provision a Pi as the hub (infra/README.md)"
	@echo "make cloud           create the VPS, install and restore backup (not implemented yet)"
	@echo "make lint            run every pre-commit hook on all files"

pi:
	@test -n "$(HOST)" || (echo "usage: make pi HOST=<name>" && exit 2)
	ansible-playbook -i '$(HOST),' infra/ansible/pi.yml $(if $(VERSION),-e hub_version=$(VERSION))

cloud:
	@echo "cloud provisioning not implemented yet" && exit 1

lint:
	pre-commit run --all-files
