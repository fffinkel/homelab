SECRETS := inventory/group_vars/all/secrets.yml
PLAY    := ansible-playbook

.PHONY: help secrets udm flash bootstrap k3s site upgrade ping lint

help:  ## Show targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-10s %s\n", $$1, $$2}'

secrets:  ## Generate gitignored secrets.yml (k3s join token) if missing
	@test -f $(SECRETS) && echo "$(SECRETS) already exists" || \
	  (umask 077; printf 'k3s_token: "%s"\n' "$$(openssl rand -hex 32)" > $(SECRETS) && echo "wrote $(SECRETS)")

udm:  ## Install/refresh TFTP netboot hook on the UDM Pro (re-run after firmware updates)
	udm/install.sh

flash:  ## Flash an SD card: make flash HOST=pi1 DISK=disk4
	scripts/flash-sd.sh $(HOST) $(DISK)

ping:  ## Check Ansible can reach all nodes
	ansible cluster -m ping

bootstrap:  ## Base OS + publish boot files + switch EEPROM to netboot
	$(PLAY) playbooks/bootstrap.yml

k3s:  ## Install/upgrade k3s and fetch ./kubeconfig
	$(PLAY) playbooks/k3s.yml

site: bootstrap k3s  ## Everything

upgrade:  ## Rolling OS upgrade (drain, apt, re-publish boot files, reboot)
	$(PLAY) playbooks/upgrade.yml

lint:  ## Lint shell and Ansible
	shellcheck udm/*.sh scripts/*.sh
	ansible-lint playbooks/ roles/
