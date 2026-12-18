#!/usr/bin/env bash
# secrets.sh: alta y rotación de los secretos de los environments de GitHub sin
# que el valor pase por argv, por el historial del shell ni por un fichero sin
# proteger (docs/seguridad.md, inventario de secretos).
#
#   scripts/secrets.sh list                 qué secretos hay y cuáles faltan
#   scripts/secrets.sh set <env> <NOMBRE>   pide el valor sin eco (o lo lee de stdin)
#   scripts/secrets.sh rotate-plan-key      genera y guarda una PLAN_ENC_KEY nueva
#
#   DRY_RUN=1   enseña lo que haría sin tocar nada
#
# El valor va de la terminal (read -s) o de stdin directamente a `gh secret set`
# por stdin: nunca aparece en `ps`, en ~/.zsh_history ni en un temporal legible.
set -euo pipefail
umask 077

REPO="${REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
DRY_RUN="${DRY_RUN:-0}"

# Inventario esperado (el mismo que comprueba `make preflight`).
declare -A EXPECTED=(
  [production]="PM_APPLY_TOKEN TF_API_TOKEN ANSIBLE_SSH_KEY PLAN_ENC_KEY"
  [plan]="PM_PLAN_TOKEN TF_API_TOKEN"
)

die() { echo "secrets: $*" >&2; exit 1; }

have() { # env nombre -> 0 si existe
  gh api "repos/$REPO/environments/$1/secrets" -q '.secrets[].name' 2>/dev/null | grep -qx "$2"
}

validate() { # nombre valor -> falla con un mensaje si el formato no cuadra
  case "$1" in
    PM_APPLY_TOKEN|PM_PLAN_TOKEN)
      [[ "$2" =~ ^[A-Za-z0-9._-]+@[A-Za-z0-9.-]+![A-Za-z0-9._-]+=[0-9a-fA-F-]{36}$ ]] ||
        die "$1 no tiene el formato usuario@realm!id=uuid" ;;
    ANSIBLE_SSH_KEY)
      grep -q -- '-----BEGIN OPENSSH PRIVATE KEY-----' <<<"$2" || die "$1 no parece una clave privada OpenSSH" ;;
    PLAN_ENC_KEY)
      (( ${#2} >= 32 )) || die "$1 demasiado corta (mínimo 32 caracteres)" ;;
  esac
}

put() { # env nombre (valor por stdin)
  local env=$1 name=$2 value
  value="$(cat)"
  [[ -n "$value" ]] || die "valor vacío para $env/$name"
  validate "$name" "$value"
  if [[ "$DRY_RUN" == "1" ]]; then
    echo "DRY_RUN: guardaría $env/$name (${#value} caracteres) en $REPO"; return
  fi
  printf '%s' "$value" | gh secret set "$name" --env "$env" -R "$REPO"
  echo "✓ $env/$name guardado"
}

case "${1:-}" in
  list)
    for env in "${!EXPECTED[@]}"; do
      for s in ${EXPECTED[$env]}; do
        if have "$env" "$s"; then echo "  ✓ $env/$s"; else echo "  ✗ $env/$s (falta)"; fi
      done
    done ;;
  set)
    env="${2:-}"; name="${3:-}"
    [[ -n "$env" && -n "$name" ]] || die "uso: secrets.sh set <env> <NOMBRE>"
    [[ " ${EXPECTED[$env]:-} " == *" $name "* ]] || die "$env/$name no está en el inventario (ver docs/seguridad.md)"
    if [[ -t 0 ]]; then
      if [[ "$name" == ANSIBLE_SSH_KEY ]]; then
        die "la clave SSH va por stdin: scripts/secrets.sh set production ANSIBLE_SSH_KEY < clave"
      fi
      read -r -s -p "Valor de $env/$name: " v; echo
      printf '%s' "$v" | put "$env" "$name"; unset v
    else
      put "$env" "$name"
    fi ;;
  rotate-plan-key)
    # Clave simétrica que cifra el plan entre jobs (scripts/encrypt-plan.sh). No hace
    # falta guardarla en ningún otro sitio: un plan en vuelo con la clave vieja falla
    # y se vuelve a planificar.
    openssl rand -base64 48 | tr -d '\n' | put production PLAN_ENC_KEY ;;
  *)
    sed -n '2,14p' "$0"; exit 2 ;;
esac
