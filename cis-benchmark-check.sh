#!/bin/bash

# ==============================================
# Script: cis-benchmark-check.sh
# Autor: Felipe Roman
# Web: https://www.orangebox.cl
# Email: froman@orangebox.cl
# Descripcion: Verificador de cumplimiento CIS Benchmark
#              Para RHEL/CentOS/Rocky/AlmaLinux 7,8,9,10
#              Los tests en WARN o FAIL incluyen recomendaciones de mitigación
# ==============================================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m'

REPORT_FILE="${ORANGEBOX_CIS_REPORT_FILE:-reporte_orangebox_cis_benchmark.log}"
TOTAL_TESTS=0
# Print mitigations with the package manager available on the current host.
if command -v dnf >/dev/null 2>&1; then
  PKG_MANAGER=dnf
elif command -v yum >/dev/null 2>&1; then
  PKG_MANAGER=yum
else
  PKG_MANAGER="yum/dnf no disponible"
fi
CIS_OS_ID=""
CIS_OS_MAJOR=""
PASSED=0
FAILED=0
WARN=0
NOT_APPLICABLE=0
CIS_PROFILE="No determinado"
CIS_PROFILE_STATUS="Perfil oficial no mapeado"
CIS_PROFILE_VERSION=""

# Detect the latest published CIS benchmark for the detected EL-family release.
# The local checker remains a subset of controls and must not claim full CIS conformance.
detect_cis_profile() {
  local os_id="" version="" major="" pretty=""
  if [ -r /etc/os-release ]; then
    os_id="$(awk -F= '/^ID=/{gsub(/"/, "", $2); print tolower($2); exit}' /etc/os-release)"
    version="$(awk -F= '/^VERSION_ID=/{gsub(/"/, "", $2); print $2; exit}' /etc/os-release)"
    pretty="$(awk -F= '/^PRETTY_NAME=/{sub(/^[^=]*=/, ""); gsub(/"/, ""); print; exit}' /etc/os-release)"
  elif [ -r /etc/redhat-release ]; then
    pretty="$(cat /etc/redhat-release)"
    os_id="$(printf '%s' "$pretty" | tr '[:upper:]' '[:lower:]')"
    version="$(printf '%s\n' "$pretty" | sed -nE 's/.*release[[:space:]]+([0-9]+(\.[0-9]+)*).*/\1/p')"
  fi
  major="${version%%.*}"
  CIS_OS_ID="$os_id"
  CIS_OS_MAJOR="$major"

  case "$os_id:$major" in
    rhel:8) CIS_PROFILE="CIS Red Hat Enterprise Linux 8 Benchmark"; CIS_PROFILE_VERSION="4.0.0" ;;
    rhel:9) CIS_PROFILE="CIS Red Hat Enterprise Linux 9 Benchmark"; CIS_PROFILE_VERSION="3.0.0" ;;
    rhel:10) CIS_PROFILE="CIS Red Hat Enterprise Linux 10 Benchmark"; CIS_PROFILE_VERSION="1.0.1" ;;
    almalinux:8) CIS_PROFILE="CIS AlmaLinux OS 8 Benchmark"; CIS_PROFILE_VERSION="4.0.0" ;;
    almalinux:9) CIS_PROFILE="CIS AlmaLinux OS 9 Benchmark"; CIS_PROFILE_VERSION="3.0.0" ;;
    almalinux:10) CIS_PROFILE="CIS AlmaLinux OS 10 Benchmark"; CIS_PROFILE_VERSION="1.0.0" ;;
    rocky:8) CIS_PROFILE="CIS Rocky Linux 8 Benchmark"; CIS_PROFILE_VERSION="3.0.0" ;;
    rocky:9) CIS_PROFILE="CIS Rocky Linux 9 Benchmark"; CIS_PROFILE_VERSION="3.0.0" ;;
    rocky:10) CIS_PROFILE="CIS Rocky Linux 10 Benchmark"; CIS_PROFILE_VERSION="1.0.0" ;;
    ol:8|oracle:8) CIS_PROFILE="CIS Oracle Linux 8 Benchmark"; CIS_PROFILE_VERSION="4.0.0" ;;
    ol:9|oracle:9) CIS_PROFILE="CIS Oracle Linux 9 Benchmark"; CIS_PROFILE_VERSION="3.0.0" ;;
    ol:10|oracle:10) CIS_PROFILE="CIS Oracle Linux 10 Benchmark"; CIS_PROFILE_VERSION="1.0.0" ;;
    centos:8)
      if printf '%s' "$pretty" | grep -qi 'stream'; then
        CIS_PROFILE="CentOS Stream 8 (sin perfil CIS vigente exacto)"
        CIS_PROFILE_STATUS="Sistema fuera de soporte/perfil no equivalente"
      else
        CIS_PROFILE="CentOS 8 legacy (perfil vigente no mapeado)"
      fi
      ;;
    centos:*)
      CIS_PROFILE="CentOS $major (perfil CIS vigente exacto no mapeado)"
      CIS_PROFILE_STATUS="Legacy/versión no mapeada; pruebas locales únicamente"
      ;;
    *)
      CIS_PROFILE="${pretty:-Distribución EL no reconocida por el mapa CIS}"
      CIS_PROFILE_STATUS="Perfil oficial no mapeado; pruebas locales únicamente"
      ;;
  esac

  if [ -n "$CIS_PROFILE_VERSION" ]; then
    CIS_PROFILE="$CIS_PROFILE v$CIS_PROFILE_VERSION"
    CIS_PROFILE_STATUS="Referencia catalogada; cobertura de este script parcial"
  fi
}

# ==============================================
# FUNCION PARA ESCRIBIR EN REPORTE Y PANTALLA
# ==============================================
log_result() {
  local status="$1"
  local title="$2"
  local details="$3"
  local mitigation="$4"
  local color="$5"

  echo -e "${color}[${status}]${NC} ${title}"
  if [ -n "$details" ]; then
    echo -e "  ${details}"
  fi
  if [ "$status" = "FAIL" ] || [ "$status" = "WARN" ]; then
    if [ -n "$mitigation" ]; then
      echo -e "  ${BLUE}🔧 Mitigacion:${NC} ${mitigation}"
    fi
  fi
  echo "[${status}] ${title}" >>"$REPORT_FILE"
  if [ -n "$details" ]; then
    echo "  ${details}" >>"$REPORT_FILE"
  fi
  if [ "$status" = "FAIL" ] || [ "$status" = "WARN" ]; then
    if [ -n "$mitigation" ]; then
      echo "  Mitigacion: ${mitigation}" >>"$REPORT_FILE"
    fi
  fi
}

# ==============================================
# FUNCION PARA EJECUTAR UN TEST
# ==============================================
run_test() {
  local test_name="$1"
  local test_func="$2"

  TOTAL_TESTS=$((TOTAL_TESTS + 1))
  echo -e "\n${BLUE}[*]${NC} Test: ${test_name}" | tee -a "$REPORT_FILE"

  if $test_func; then
    PASSED=$((PASSED + 1))
    return 0
  else
    local exit_code=$?
    case "$exit_code" in
      2) WARN=$((WARN + 1)) ;;
      3) NOT_APPLICABLE=$((NOT_APPLICABLE + 1)) ;;
      *) FAILED=$((FAILED + 1)) ;;
    esac
    return 1
  fi
}

# ==============================================
# FUNCIONES DE UTILIDAD
# ==============================================
is_system_account() {
  local username=$1
  local system_accounts="sync shutdown halt operator"
  for sys_acc in $system_accounts; do
    if [ "$username" = "$sys_acc" ]; then
      return 0
    fi
  done
  return 1
}

# Filesystem paths must be exact mountpoints for partition and mount-option checks.
# findmnt --target /tmp can return the parent filesystem and produce false PASSes;
# inspect the complete active mount table and match TARGET exactly instead.
cis_mount_is_exact() {
  local mountpoint="$1"
  if command -v findmnt >/dev/null 2>&1; then
    findmnt -rn -o TARGET 2>/dev/null |
      awk -v expected="$mountpoint" '$0 == expected { found=1 } END { exit(found ? 0 : 1) }'
    return $?
  fi
  [ -r /proc/mounts ] || return 2
  awk -v expected="$mountpoint" '$2 == expected { found=1; exit } END { exit(found ? 0 : 1) }' /proc/mounts
}

cis_mount_option_enabled() {
  local mountpoint="$1" option="$2" options=""
  cis_mount_is_exact "$mountpoint" || return $?
  if command -v findmnt >/dev/null 2>&1; then
    options="$(findmnt -rn -o TARGET,OPTIONS 2>/dev/null |
      awk -v expected="$mountpoint" '$1 == expected { print $2; exit }')"
  else
    options="$(awk -v expected="$mountpoint" '$2 == expected { print $4; exit }' /proc/mounts 2>/dev/null)"
  fi
  [ -n "$options" ] || return 1
  case ",$options," in
    *,"$option",*) return 0 ;;
    *) return 1 ;;
  esac
}


# Search active kernel arguments in /proc/cmdline, GRUB, BLS and grubby output.
# A whole-line comment is ignored so documentation/comments never count as evidence.
cis_stream_has_kernel_argument() {
  local argument="$1"
  awk -v wanted="$argument" '
    /^[[:space:]]*#/ { next }
    {
      line=$0
      sub(/[[:space:]]+#.*/, "", line)
      n=split(line, tokens, /[[:space:],"]+/)
      for (i=1; i<=n; i++) if (tokens[i] == wanted) found=1
    }
    END { exit(found ? 0 : 1) }
  '
}

cis_file_has_kernel_argument() {
  local file="$1" argument="$2"
  [ -r "$file" ] || return 2
  cis_stream_has_kernel_argument "$argument" < "$file"
}

# Service state helpers for both systemd and legacy SysV init.
# Return codes: 0=yes, 1=no, 2=state cannot be determined.
cis_service_is_enabled() {
  local service_name="$1" output=""
  if command -v systemctl >/dev/null 2>&1; then
    systemctl is-enabled "$service_name" >/dev/null 2>&1
    return $?
  fi
  command -v chkconfig >/dev/null 2>&1 || return 2
  output="$(chkconfig --list "$service_name" 2>/dev/null)" || return 1
  printf '%s\n' "$output" | grep -Eq '(^|[[:space:]])(3|4|5):on([[:space:]]|$)'
}

cis_service_is_active() {
  local service_name="$1" rc=0
  if command -v systemctl >/dev/null 2>&1; then
    systemctl is-active --quiet "$service_name" >/dev/null 2>&1
    return $?
  fi
  command -v service >/dev/null 2>&1 || return 2
  service "$service_name" status >/dev/null 2>&1
  rc=$?
  # SysV init scripts commonly return 3 when a service is stopped.
  # Normalize every non-zero status to "inactive" (1); reserve 2 for
  # the case where the status tool itself is unavailable.
  [ "$rc" -eq 0 ] && return 0
  return 1
}

# Read the effective systemd config including drop-ins when systemd-analyze supports it.
# If drop-ins exist but effective ordering cannot be resolved, return "unverifiable".
cis_systemd_config_dump() {
  local unit="$1" base_file="$2" candidate effective=""
  # Capture the effective dump once. Besides avoiding a second invocation,
  # this preserves the exact output whose exit status was validated.
  if command -v systemd-analyze >/dev/null 2>&1; then
    if effective="$(systemd-analyze cat-config "$unit" 2>/dev/null)"; then
      printf '%s\n' "$effective"
      return 0
    fi
  fi

  for candidate in \
    /etc/systemd/coredump.conf.d/*.conf \
    /run/systemd/coredump.conf.d/*.conf \
    /usr/local/lib/systemd/coredump.conf.d/*.conf \
    /usr/lib/systemd/coredump.conf.d/*.conf \
    /lib/systemd/coredump.conf.d/*.conf; do
    [ -e "$candidate" ] || continue
    return 2
  done
  [ -r "$base_file" ] || return 2
  cat "$base_file"
}

cis_systemd_config_value() {
  local unit="$1" base_file="$2" section="$3" key="$4" config=""
  config="$(cis_systemd_config_dump "$unit" "$base_file")" || return 2
  printf '%s\n' "$config" | awk -v wanted_section="$section" -v wanted_key="$key" '
    function trim(s) {
      sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s
    }
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    /^[[:space:]]*\[[^]]+\][[:space:]]*$/ {
      section=$0
      sub(/^[[:space:]]*\[/, "", section)
      sub(/\][[:space:]]*$/, "", section)
      next
    }
    section == wanted_section {
      line=$0
      sub(/[[:space:]]+#.*/, "", line)
      equal=index(line, "=")
      if (equal > 0) {
        key=trim(substr(line, 1, equal-1))
        value=trim(substr(line, equal+1))
        if (key == wanted_key) { current=value; found=1 }
      }
    }
    END { if (found) { print current; exit 0 } exit 1 }
  '
}

# ==============================================
# 1.1.1.1 - DESHABILITAR SQUASHFS (CORREGIDO)
# ==============================================
check_squashfs() {
  local module="squashfs"
  local conf_file="/etc/modprobe.d/99-disable-${module}.conf"

  # Verificar si el modulo existe en el sistema
  if modprobe -n -v "$module" 2>&1 | grep -q "not found"; then
    log_result "PASS" "1.1.1.1 - Deshabilitar montaje de sistemas de archivos squashfs" "El modulo no existe en el sistema" "" "$GREEN"
    return 0
  fi

  # Verificar si esta deshabilitado por configuracion
  if grep -rq "^install $module /bin/false" /etc/modprobe.d/ 2>/dev/null; then
    # Verificar si esta cargado actualmente
    if lsmod | grep -q "^$module"; then
      log_result "WARN" "1.1.1.1 - Deshabilitar montaje de sistemas de archivos squashfs" "Modulo configurado para no cargarse, pero actualmente esta cargado" "Ejecutar: rmmod $module para descargarlo" "$YELLOW"
      return 2
    else
      log_result "PASS" "1.1.1.1 - Deshabilitar montaje de sistemas de archivos squashfs" "Modulo configurado para no cargarse y no esta activo" "" "$GREEN"
      return 0
    fi
  fi

  # Verificar si el modulo esta cargado actualmente
  if lsmod | grep -q "^$module"; then
    log_result "FAIL" "1.1.1.1 - Deshabilitar montaje de sistemas de archivos squashfs" "El modulo esta cargado y no configurado para bloquearse" "Crear archivo /etc/modprobe.d/99-disable-squashfs.conf con: install squashfs /bin/false y blacklist squashfs. Luego ejecutar: rmmod squashfs" "$RED"
    return 1
  fi

  # Si llego aqui, el modulo existe pero no esta cargado ni configurado
  log_result "FAIL" "1.1.1.1 - Deshabilitar montaje de sistemas de archivos squashfs" "El modulo puede ser cargado (no configurado para bloquearse)" "Crear archivo /etc/modprobe.d/99-disable-squashfs.conf con: install squashfs /bin/false y blacklist squashfs" "$RED"
  return 1
}

# ==============================================
# 1.1.1.2 - DESHABILITAR UDF (CORREGIDO)
# ==============================================
check_udf() {
  local module="udf"
  local conf_file="/etc/modprobe.d/99-disable-${module}.conf"

  if modprobe -n -v "$module" 2>&1 | grep -q "not found"; then
    log_result "PASS" "1.1.1.2 - Deshabilitar montaje de sistemas de archivos udf" "El modulo no existe en el sistema" "" "$GREEN"
    return 0
  fi

  if grep -rq "^install $module /bin/false" /etc/modprobe.d/ 2>/dev/null; then
    if lsmod | grep -q "^$module"; then
      log_result "WARN" "1.1.1.2 - Deshabilitar montaje de sistemas de archivos udf" "Modulo configurado para no cargarse, pero actualmente esta cargado" "Ejecutar: rmmod $module" "$YELLOW"
      return 2
    else
      log_result "PASS" "1.1.1.2 - Deshabilitar montaje de sistemas de archivos udf" "Modulo configurado para no cargarse y no esta activo" "" "$GREEN"
      return 0
    fi
  fi

  if lsmod | grep -q "^$module"; then
    log_result "FAIL" "1.1.1.2 - Deshabilitar montaje de sistemas de archivos udf" "El modulo esta cargado y no configurado" "Crear archivo /etc/modprobe.d/99-disable-udf.conf con: install udf /bin/false y blacklist udf. Luego ejecutar: rmmod udf" "$RED"
    return 1
  fi

  log_result "FAIL" "1.1.1.2 - Deshabilitar montaje de sistemas de archivos udf" "El modulo puede ser cargado (no configurado para bloquearse)" "Crear archivo /etc/modprobe.d/99-disable-udf.conf con: install udf /bin/false y blacklist udf" "$RED"
  return 1
}

# ==============================================
# 1.1.2.1 - ASEGURAR PARTICION SEPARADA PARA /tmp
# ==============================================
check_tmp_partition() {
  if cis_mount_is_exact "/tmp"; then
    log_result "PASS" "1.1.2.1 - Asegurar que /tmp es una particion separada" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.2.1 - Asegurar que /tmp es una particion separada" "/tmp no es una particion separada" "Durante la instalacion, crear una particion separada para /tmp. En sistemas existentes, usar LVM para crear un volumen para /tmp y mover los datos" "$RED"
  return 1
}

# ==============================================
# 1.1.2.2 - OPCION NODEV EN /tmp
# ==============================================
check_tmp_nodev() {
  if cis_mount_option_enabled "/tmp" "nodev"; then
    log_result "PASS" "1.1.2.2 - Asegurar opcion nodev en particion /tmp" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.2.2 - Asegurar opcion nodev en particion /tmp" "nodev no esta configurado en /tmp" "Editar /etc/fstab y agregar nodev a las opciones de montaje de /tmp. Ejecutar: mount -o remount,nodev /tmp" "$RED"
  return 1
}

# ==============================================
# 1.1.2.3 - OPCION NOEXEC EN /tmp
# ==============================================
check_tmp_noexec() {
  if cis_mount_option_enabled "/tmp" "noexec"; then
    log_result "PASS" "1.1.2.3 - Asegurar opcion noexec en particion /tmp" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.2.3 - Asegurar opcion noexec en particion /tmp" "noexec no esta configurado en /tmp" "Editar /etc/fstab y agregar noexec a las opciones de montaje de /tmp. Ejecutar: mount -o remount,noexec /tmp" "$RED"
  return 1
}

# ==============================================
# 1.1.2.4 - OPCION NOSUID EN /tmp
# ==============================================
check_tmp_nosuid() {
  if cis_mount_option_enabled "/tmp" "nosuid"; then
    log_result "PASS" "1.1.2.4 - Asegurar opcion nosuid en particion /tmp" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.2.4 - Asegurar opcion nosuid en particion /tmp" "nosuid no esta configurado en /tmp" "Editar /etc/fstab y agregar nosuid a las opciones de montaje de /tmp. Ejecutar: mount -o remount,nosuid /tmp" "$RED"
  return 1
}

# ==============================================
# 1.1.3.1 - ASEGURAR PARTICION SEPARADA PARA /var
# ==============================================
check_var_partition() {
  if cis_mount_is_exact "/var"; then
    log_result "PASS" "1.1.3.1 - Asegurar particion separada para /var" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.3.1 - Asegurar particion separada para /var" "/var no es una particion separada" "Durante la instalacion, crear una particion separada para /var. En sistemas existentes con LVM, crear un volumen para /var y migrar los datos" "$RED"
  return 1
}

# ==============================================
# 1.1.3.2 - OPCION NODEV EN /var
# ==============================================
check_var_nodev() {
  if cis_mount_option_enabled "/var" "nodev"; then
    log_result "PASS" "1.1.3.2 - Asegurar opcion nodev en particion /var" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.3.2 - Asegurar opcion nodev en particion /var" "nodev no esta configurado en /var" "Editar /etc/fstab y agregar nodev a las opciones de montaje de /var. Ejecutar: mount -o remount,nodev /var" "$RED"
  return 1
}

# ==============================================
# 1.1.3.3 - OPCION NOSUID EN /var
# ==============================================
check_var_nosuid() {
  if cis_mount_option_enabled "/var" "nosuid"; then
    log_result "PASS" "1.1.3.3 - Asegurar opcion nosuid en particion /var" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.3.3 - Asegurar opcion nosuid en particion /var" "nosuid no esta configurado en /var" "Editar /etc/fstab y agregar nosuid a las opciones de montaje de /var. Ejecutar: mount -o remount,nosuid /var" "$RED"
  return 1
}

# ==============================================
# 1.1.4.1 - ASEGURAR PARTICION SEPARADA PARA /var/tmp
# ==============================================
check_var_tmp_partition() {
  if cis_mount_is_exact "/var/tmp"; then
    log_result "PASS" "1.1.4.1 - Asegurar particion separada para /var/tmp" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.4.1 - Asegurar particion separada para /var/tmp" "/var/tmp no es una particion separada" "Crear particion separada para /var/tmp. En sistemas con LVM, crear volumen y configurar en /etc/fstab" "$RED"
  return 1
}

# ==============================================
# 1.1.4.2 - OPCION NOEXEC EN /var/tmp
# ==============================================
check_var_tmp_noexec() {
  if cis_mount_option_enabled "/var/tmp" "noexec"; then
    log_result "PASS" "1.1.4.2 - Asegurar opcion noexec en particion /var/tmp" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.4.2 - Asegurar opcion noexec en particion /var/tmp" "noexec no esta configurado en /var/tmp" "Editar /etc/fstab y agregar noexec a las opciones de montaje de /var/tmp. Ejecutar: mount -o remount,noexec /var/tmp" "$RED"
  return 1
}

# ==============================================
# 1.1.4.3 - OPCION NOSUID EN /var/tmp
# ==============================================
check_var_tmp_nosuid() {
  if cis_mount_option_enabled "/var/tmp" "nosuid"; then
    log_result "PASS" "1.1.4.3 - Asegurar opcion nosuid en particion /var/tmp" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.4.3 - Asegurar opcion nosuid en particion /var/tmp" "nosuid no esta configurado en /var/tmp" "Editar /etc/fstab y agregar nosuid a las opciones de montaje de /var/tmp. Ejecutar: mount -o remount,nosuid /var/tmp" "$RED"
  return 1
}

# ==============================================
# 1.1.4.4 - OPCION NODEV EN /var/tmp
# ==============================================
check_var_tmp_nodev() {
  if cis_mount_option_enabled "/var/tmp" "nodev"; then
    log_result "PASS" "1.1.4.4 - Asegurar opcion nodev en particion /var/tmp" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.4.4 - Asegurar opcion nodev en particion /var/tmp" "nodev no esta configurado en /var/tmp" "Editar /etc/fstab y agregar nodev a las opciones de montaje de /var/tmp. Ejecutar: mount -o remount,nodev /var/tmp" "$RED"
  return 1
}

# ==============================================
# 1.1.5.1 - ASEGURAR PARTICION SEPARADA PARA /var/log
# ==============================================
check_var_log_partition() {
  if cis_mount_is_exact "/var/log"; then
    log_result "PASS" "1.1.5.1 - Asegurar particion separada para /var/log" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.5.1 - Asegurar particion separada para /var/log" "/var/log no es una particion separada" "Crear particion separada para /var/log. Los logs pueden llenar la particion root si no estan separados" "$RED"
  return 1
}

# ==============================================
# 1.1.5.2 - OPCION NODEV EN /var/log
# ==============================================
check_var_log_nodev() {
  if cis_mount_option_enabled "/var/log" "nodev"; then
    log_result "PASS" "1.1.5.2 - Asegurar opcion nodev en particion /var/log" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.5.2 - Asegurar opcion nodev en particion /var/log" "nodev no esta configurado en /var/log" "Editar /etc/fstab y agregar nodev a las opciones de montaje de /var/log. Ejecutar: mount -o remount,nodev /var/log" "$RED"
  return 1
}

# ==============================================
# 1.1.5.3 - OPCION NOEXEC EN /var/log
# ==============================================
check_var_log_noexec() {
  if cis_mount_option_enabled "/var/log" "noexec"; then
    log_result "PASS" "1.1.5.3 - Asegurar opcion noexec en particion /var/log" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.5.3 - Asegurar opcion noexec en particion /var/log" "noexec no esta configurado en /var/log" "Editar /etc/fstab y agregar noexec a las opciones de montaje de /var/log. Ejecutar: mount -o remount,noexec /var/log" "$RED"
  return 1
}

# ==============================================
# 1.1.5.4 - OPCION NOSUID EN /var/log
# ==============================================
check_var_log_nosuid() {
  if cis_mount_option_enabled "/var/log" "nosuid"; then
    log_result "PASS" "1.1.5.4 - Asegurar opcion nosuid en particion /var/log" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.5.4 - Asegurar opcion nosuid en particion /var/log" "nosuid no esta configurado en /var/log" "Editar /etc/fstab y agregar nosuid a las opciones de montaje de /var/log. Ejecutar: mount -o remount,nosuid /var/log" "$RED"
  return 1
}

# ==============================================
# 1.1.6.1 - ASEGURAR PARTICION SEPARADA PARA /var/log/audit
# ==============================================
check_var_log_audit_partition() {
  if cis_mount_is_exact "/var/log/audit"; then
    log_result "PASS" "1.1.6.1 - Asegurar particion separada para /var/log/audit" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.6.1 - Asegurar particion separada para /var/log/audit" "/var/log/audit no es una particion separada" "Los logs de auditoria pueden crecer rapidamente. Crear particion separada para /var/log/audit" "$RED"
  return 1
}

# ==============================================
# 1.1.6.2 - OPCION NOEXEC EN /var/log/audit
# ==============================================
check_var_log_audit_noexec() {
  if cis_mount_option_enabled "/var/log/audit" "noexec"; then
    log_result "PASS" "1.1.6.2 - Asegurar opcion noexec en particion /var/log/audit" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.6.2 - Asegurar opcion noexec en particion /var/log/audit" "noexec no esta configurado en /var/log/audit" "Editar /etc/fstab y agregar noexec. Ejecutar: mount -o remount,noexec /var/log/audit" "$RED"
  return 1
}

# ==============================================
# 1.1.6.3 - OPCION NODEV EN /var/log/audit
# ==============================================
check_var_log_audit_nodev() {
  if cis_mount_option_enabled "/var/log/audit" "nodev"; then
    log_result "PASS" "1.1.6.3 - Asegurar opcion nodev en particion /var/log/audit" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.6.3 - Asegurar opcion nodev en particion /var/log/audit" "nodev no esta configurado en /var/log/audit" "Editar /etc/fstab y agregar nodev. Ejecutar: mount -o remount,nodev /var/log/audit" "$RED"
  return 1
}

# ==============================================
# 1.1.6.4 - OPCION NOSUID EN /var/log/audit
# ==============================================
check_var_log_audit_nosuid() {
  if cis_mount_option_enabled "/var/log/audit" "nosuid"; then
    log_result "PASS" "1.1.6.4 - Asegurar opcion nosuid en particion /var/log/audit" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.6.4 - Asegurar opcion nosuid en particion /var/log/audit" "nosuid no esta configurado en /var/log/audit" "Editar /etc/fstab y agregar nosuid. Ejecutar: mount -o remount,nosuid /var/log/audit" "$RED"
  return 1
}

# ==============================================
# 1.1.7.1 - ASEGURAR PARTICION SEPARADA PARA /home
# ==============================================
check_home_partition() {
  if cis_mount_is_exact "/home"; then
    log_result "PASS" "1.1.7.1 - Asegurar particion separada para /home" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.7.1 - Asegurar particion separada para /home" "/home no es una particion separada" "Los usuarios pueden llenar la particion root con datos. Crear particion separada para /home" "$RED"
  return 1
}

# ==============================================
# 1.1.7.2 - OPCION NODEV EN /home
# ==============================================
check_home_nodev() {
  if cis_mount_option_enabled "/home" "nodev"; then
    log_result "PASS" "1.1.7.2 - Asegurar opcion nodev en particion /home" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.7.2 - Asegurar opcion nodev en particion /home" "nodev no esta configurado en /home" "Editar /etc/fstab y agregar nodev. Ejecutar: mount -o remount,nodev /home" "$RED"
  return 1
}

# ==============================================
# 1.1.7.3 - OPCION NOSUID EN /home
# ==============================================
check_home_nosuid() {
  if cis_mount_option_enabled "/home" "nosuid"; then
    log_result "PASS" "1.1.7.3 - Asegurar opcion nosuid en particion /home" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.7.3 - Asegurar opcion nosuid en particion /home" "nosuid no esta configurado en /home" "Editar /etc/fstab y agregar nosuid. Ejecutar: mount -o remount,nosuid /home" "$RED"
  return 1
}

# ==============================================
# 1.1.8.1 - ASEGURAR PARTICION SEPARADA PARA /dev/shm
# ==============================================
check_dev_shm_partition() {
  if cis_mount_is_exact "/dev/shm"; then
    log_result "PASS" "1.1.8.1 - Asegurar /dev/shm como particion separada" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.8.1 - Asegurar /dev/shm como particion separada" "/dev/shm no es una particion separada" "Agregar entrada en /etc/fstab: tmpfs /dev/shm tmpfs defaults,noexec,nodev,nosuid 0 0" "$RED"
  return 1
}

# ==============================================
# 1.1.8.2 - OPCION NODEV EN /dev/shm
# ==============================================
check_dev_shm_nodev() {
  if cis_mount_option_enabled "/dev/shm" "nodev"; then
    log_result "PASS" "1.1.8.2 - Asegurar opcion nodev en /dev/shm" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.8.2 - Asegurar opcion nodev en /dev/shm" "nodev no esta configurado en /dev/shm" "Remontar con: mount -o remount,nodev /dev/shm y actualizar /etc/fstab" "$RED"
  return 1
}

# ==============================================
# 1.1.8.3 - OPCION NOEXEC EN /dev/shm
# ==============================================
check_dev_shm_noexec() {
  if cis_mount_option_enabled "/dev/shm" "noexec"; then
    log_result "PASS" "1.1.8.3 - Asegurar opcion noexec en /dev/shm" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.8.3 - Asegurar opcion noexec en /dev/shm" "noexec no esta configurado en /dev/shm" "Remontar con: mount -o remount,noexec /dev/shm y actualizar /etc/fstab" "$RED"
  return 1
}

# ==============================================
# 1.1.8.4 - OPCION NOSUID EN /dev/shm
# ==============================================
check_dev_shm_nosuid() {
  if cis_mount_option_enabled "/dev/shm" "nosuid"; then
    log_result "PASS" "1.1.8.4 - Asegurar opcion nosuid en /dev/shm" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.1.8.4 - Asegurar opcion nosuid en /dev/shm" "nosuid no esta configurado en /dev/shm" "Remontar con: mount -o remount,nosuid /dev/shm y actualizar /etc/fstab" "$RED"
  return 1
}

# ==============================================
# 1.1.9 - DESHABILITAR USB STORAGE
# ==============================================
check_usb_storage() {
  if modprobe -n -v usb-storage 2>&1 | grep -q "install /bin/true\|not found"; then
    if ! lsmod | grep -q "^usb-storage"; then
      log_result "PASS" "1.1.9 - Deshabilitar almacenamiento USB" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "1.1.9 - Deshabilitar almacenamiento USB" "El modulo usb-storage esta habilitado" "Crear archivo /etc/modprobe.d/usb-storage.conf con: install usb-storage /bin/true. Luego ejecutar: rmmod usb-storage" "$RED"
  return 1
}

# ==============================================
# 1.2.2 - ASEGURAR GPGCHECK ACTIVADO GLOBALMENTE
# ==============================================
check_gpgcheck() {
  local config="" global_value="" disabled_repos="" file

  # Read the package manager's active global config; comments are not settings.
  if command -v dnf >/dev/null 2>&1; then config="/etc/dnf/dnf.conf"; else config="/etc/yum.conf"; fi
  if [ -r "$config" ]; then
    global_value="$(awk -F= '
      /^[[:space:]]*#/ || /^[[:space:]]*$/ {next}
      {
        key=$1; gsub(/[[:space:]]/, "", key)
        if (key=="gpgcheck") {
          value=$2; sub(/[[:space:]]*#.*/, "", value); gsub(/[[:space:]]/, "", value)
          current=value
        }
      }
      END {print current}
    ' "$config")"
  fi

  # A repository-level gpgcheck=0 overrides the global setting.
  for file in /etc/yum.repos.d/*.repo; do
    [ -f "$file" ] || continue
    if awk -F= '
      /^[[:space:]]*#/ || /^[[:space:]]*$/ {next}
      {
        key=$1; gsub(/[[:space:]]/, "", key)
        if (key=="gpgcheck") {
          value=$2; sub(/[[:space:]]*#.*/, "", value); gsub(/[[:space:]]/, "", value)
          if (value=="0") found=1
        }
      }
      END {exit(found ? 0 : 1)}
    ' "$file"; then
      disabled_repos="$disabled_repos $file"
    fi
  done

  if [ "$global_value" = "1" ] && [ -z "$disabled_repos" ]; then
    log_result "PASS" "1.2.2 - Asegurar gpgcheck activado globalmente" "gpgcheck=1 activo en $config y no hay overrides activos gpgcheck=0 en repositorios." "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.2.2 - Asegurar gpgcheck activado globalmente" "Configuración efectiva: $config gpgcheck=${global_value:-no definido}; repositorios con overrides gpgcheck=0:${disabled_repos:- ninguno detectado}." "Establecer gpgcheck=1 en $config y corregir directivas activas gpgcheck=0 en /etc/yum.repos.d/*.repo. Las líneas comentadas no cuentan como configuración efectiva." "$RED"
  return 1
}

# ==============================================
# 1.3.1 - ASEGURAR AIDE INSTALADO
# ==============================================
check_aide() {
  if rpm -q aide &>/dev/null; then
    log_result "PASS" "1.3.1 - Asegurar AIDE instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "1.3.1 - Asegurar AIDE instalado" "AIDE no esta instalado" "Instalar AIDE: ${PKG_MANAGER} install aide -y. Inicializar base de datos: aide --init y mover aide.db.new.gz a aide.db.gz" "$YELLOW"
  return 2
}

# ==============================================
# 1.3.2 - ASEGURAR VERIFICACION PERIODICA DE INTEGRIDAD
# ==============================================
check_aide_timer() {
  local timer_unit=false service_unit=false cron_job=false cron_running=false
  local root_crontab="" file service_content=""

  if ! command -v aide >/dev/null 2>&1; then
    log_result "WARN" "1.3.2 - Asegurar verificacion periodica de integridad" "No se encuentra el ejecutable aide; una tarea programada no podría ejecutar la comprobación." "Instalar/inicializar AIDE primero y luego verificar el mecanismo de ejecución periódica." "$YELLOW"
    return 2
  fi

  # Accept either a complete systemd timer/service or the root-crontab mechanism used by OrangeBox.
  if command -v systemctl >/dev/null 2>&1; then
    { [ -f /etc/systemd/system/aidecheck.timer ] || [ -f /usr/lib/systemd/system/aidecheck.timer ] || [ -f /lib/systemd/system/aidecheck.timer ]; } && timer_unit=true
    { [ -f /etc/systemd/system/aidecheck.service ] || [ -f /usr/lib/systemd/system/aidecheck.service ] || [ -f /lib/systemd/system/aidecheck.service ]; } && service_unit=true
    service_content="$(systemctl cat aidecheck.service 2>/dev/null || true)"
    if systemctl is-enabled --quiet aidecheck.timer 2>/dev/null &&
       systemctl is-active --quiet aidecheck.timer 2>/dev/null &&
       $timer_unit && $service_unit &&
       printf '%s\n' "$service_content" | grep -Eq 'aide([[:space:]]|[^[:alnum:]_]).*--check|aide[[:space:]]+--check'; then
      log_result "PASS" "1.3.2 - Asegurar verificacion periodica de integridad" "aidecheck.timer habilitado/activo; servicio asociado presente y ejecuta aide --check." "" "$GREEN"
      return 0
    fi
    if systemctl is-active --quiet crond 2>/dev/null || systemctl is-active --quiet cron 2>/dev/null; then cron_running=true; fi
  elif command -v service >/dev/null 2>&1; then
    service crond status >/dev/null 2>&1 && cron_running=true
    service cron status >/dev/null 2>&1 && cron_running=true
  fi

  if command -v crontab >/dev/null 2>&1; then
    root_crontab="$(crontab -u root -l 2>/dev/null || true)"
    if printf '%s\n' "$root_crontab" | grep -Eq '^[[:space:]]*[^#[:space:]][^#]*aide[[:space:]]+--check'; then cron_job=true; fi
  fi
  for file in /etc/crontab /etc/cron.d/*; do
    [ -f "$file" ] || continue
    if grep -Eiv '^[[:space:]]*#|^[[:space:]]*$' "$file" 2>/dev/null | grep -Eq '(^|[[:space:]])/usr/sbin/aide[[:space:]]+--check|(^|[[:space:]])aide[[:space:]]+--check'; then cron_job=true; fi
  done
  if $cron_job && $cron_running; then
    log_result "PASS" "1.3.2 - Asegurar verificacion periodica de integridad" "Tarea cron activa detectada para aide --check y servicio cron en ejecución." "" "$GREEN"
    return 0
  fi

  log_result "WARN" "1.3.2 - Asegurar verificacion periodica de integridad" "No se verificó un timer systemd completo ni una tarea cron utilizable (job=$cron_job, cron_running=$cron_running)." "Configurar una tarea periódica que ejecute /usr/sbin/aide --check; se acepta root crontab o un timer systemd con unidad de servicio válida." "$YELLOW"
  return 2
}

# ==============================================
# 1.4.1 - ASEGURAR CONTRASEÑA DE BOOTLOADER
# ==============================================
check_grub_password() {
  local cfg="/boot/grub2/grub.cfg"
  if [ "${CIS_OS_MAJOR:-0}" = "6" ]; then
    cfg="/boot/grub/grub.conf"
    if [ -r "$cfg" ] && grep -Eq '^[[:space:]]*password[[:space:]]+--(md5|encrypted)([[:space:]]|$)' "$cfg"; then
      log_result "PASS" "1.4.1 - Asegurar contraseña de bootloader configurada" "Directiva de contraseña detectada en GRUB Legacy ($cfg)." "" "$GREEN"
      return 0
    fi
    log_result "WARN" "1.4.1 - Asegurar contraseña de bootloader configurada" "No se detectó password --md5/--encrypted en $cfg." "Configurar contraseña mediante el procedimiento aprobado para GRUB Legacy; grub2-setpassword no aplica a CentOS/RHEL 6." "$YELLOW"
    return 2
  fi
  if grep -q "^password" "$cfg" 2>/dev/null || grep -q "set superusers" "$cfg" 2>/dev/null; then
    log_result "PASS" "1.4.1 - Asegurar contraseña de bootloader configurada" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "1.4.1 - Asegurar contraseña de bootloader configurada" "No se encontro contraseña de bootloader" "Ejecutar: grub2-setpassword para establecer contraseña de GRUB" "$YELLOW"
  return 2
}

# ==============================================
# 1.4.2 - ASEGURAR PERMISOS EN CONFIGURACION DE BOOTLOADER
# ==============================================
check_grub_permissions() {
  local cfg="/boot/grub2/grub.cfg" perms="" owner="" group=""
  if [ "${CIS_OS_MAJOR:-0}" = "6" ]; then
    cfg="/boot/grub/grub.conf"
  fi
  perms="$(stat -c "%a" "$cfg" 2>/dev/null)"
  owner="$(stat -c "%U" "$cfg" 2>/dev/null)"
  group="$(stat -c "%G" "$cfg" 2>/dev/null)"
  if { [ "$perms" = "600" ] || [ "$perms" = "400" ]; } && [ "$owner" = "root" ] && [ "$group" = "root" ]; then
    log_result "PASS" "1.4.2 - Asegurar permisos en configuracion de bootloader" "Permisos $perms y propietario root:root en $cfg." "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.4.2 - Asegurar permisos en configuracion de bootloader" "Archivo=$cfg; permisos=${perms:-no disponible}; propietario=${owner:-desconocido}:${group:-desconocido}." "Configurar permisos 600 y propietario root:root en $cfg tras confirmar el cargador utilizado." "$RED"
  return 1
}

# ==============================================
# 1.5.1 - DESHABILITAR ALMACENAMIENTO DE CORE DUMPS
# ==============================================
check_coredump_storage() {
  local value="" rc=0
  if [ "${CIS_OS_MAJOR:-0}" = "6" ]; then
    log_result "N/A" "1.5.1 - Almacenamiento core dumps" "CentOS/RHEL 6 no utiliza systemd-coredump; este control específico no aplica." "" "$BLUE"
    return 3
  fi
  value="$(cis_systemd_config_value systemd/coredump.conf /etc/systemd/coredump.conf Coredump Storage)"
  rc=$?
  if [ "$rc" -eq 0 ] && [ "$value" = "none" ]; then
    log_result "PASS" "1.5.1 - Deshabilitar almacenamiento de core dumps" "Storage=none en la configuración efectiva de systemd, incluidos los drop-ins." "" "$GREEN"
    return 0
  fi
  if [ "$rc" -eq 2 ]; then
    log_result "WARN" "1.5.1 - Deshabilitar almacenamiento de core dumps" "No se pudo resolver con seguridad la configuración efectiva de systemd/coredump.conf y sus drop-ins." "Revisar 'systemd-analyze cat-config systemd/coredump.conf'. Si hay overrides y cat-config no está disponible, no se considera cumplimiento verificado." "$YELLOW"
    return 2
  fi
  log_result "WARN" "1.5.1 - Deshabilitar almacenamiento de core dumps" "Storage efectivo: ${value:-no definido}; se requiere Storage=none." "Configurar Storage=none en la configuración efectiva. Antes de deshabilitar los core dumps, confirmar que los equipos de soporte no dependen de ellos para diagnosticar fallos; este verificador no aplica cambios." "$YELLOW"
  return 2
}

# ==============================================
# 1.5.2 - DESHABILITAR BACKTRACES DE CORE DUMPS
# ==============================================
check_coredump_backtraces() {
  local value="" rc=0
  if [ "${CIS_OS_MAJOR:-0}" = "6" ]; then
    log_result "N/A" "1.5.2 - Backtraces core dumps" "CentOS/RHEL 6 no utiliza systemd-coredump; este control específico no aplica." "" "$BLUE"
    return 3
  fi
  value="$(cis_systemd_config_value systemd/coredump.conf /etc/systemd/coredump.conf Coredump ProcessSizeMax)"
  rc=$?
  if [ "$rc" -eq 0 ] && [ "$value" = "0" ]; then
    log_result "PASS" "1.5.2 - Deshabilitar backtraces de core dumps" "ProcessSizeMax=0 en la configuración efectiva de systemd, incluidos los drop-ins." "" "$GREEN"
    return 0
  fi
  if [ "$rc" -eq 2 ]; then
    log_result "WARN" "1.5.2 - Deshabilitar backtraces de core dumps" "No se pudo resolver con seguridad la configuración efectiva de systemd/coredump.conf y sus drop-ins." "Revisar 'systemd-analyze cat-config systemd/coredump.conf'. Si hay overrides y cat-config no está disponible, no se considera cumplimiento verificado." "$YELLOW"
    return 2
  fi
  log_result "WARN" "1.5.2 - Deshabilitar backtraces de core dumps" "ProcessSizeMax efectivo: ${value:-no definido}; se requiere ProcessSizeMax=0." "Configurar ProcessSizeMax=0 en la configuración efectiva. Esto desactiva el procesamiento de core dumps y puede reducir información para el análisis post-mortem; este verificador no aplica cambios." "$YELLOW"
  return 2
}

# ==============================================
# 1.6.1.1 - ASEGURAR SELINUX INSTALADO
# ==============================================
check_selinux_installed() {
  if rpm -q libselinux &>/dev/null; then
    log_result "PASS" "1.6.1.1 - Asegurar SELinux instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.6.1.1 - Asegurar SELinux instalado" "libselinux no esta instalado" "Instalar SELinux: ${PKG_MANAGER} install libselinux selinux-policy-targeted -y" "$RED"
  return 1
}

# ==============================================
# 1.6.1.2 - ASEGURAR SELINUX NO DESHABILITADO EN BOOTLOADER
# ==============================================
check_selinux_bootloader() {
  local runtime_available=false persistent_source=false runtime_bad=false
  local bad_sources="" file grubby_info=""

  if [ -r /proc/cmdline ]; then
    runtime_available=true
    if cis_file_has_kernel_argument /proc/cmdline "selinux=0"; then
      runtime_bad=true
      bad_sources=" /proc/cmdline (kernel activo)"
    fi
  fi

  # grubby normally enumerates effective boot entries, including BLS-based entries.
  if command -v grubby >/dev/null 2>&1; then
    grubby_info="$(grubby --info=ALL 2>/dev/null || true)"
    if [ -n "$grubby_info" ]; then
      persistent_source=true
      if printf '%s\n' "$grubby_info" | cis_stream_has_kernel_argument "selinux=0"; then
        bad_sources="$bad_sources grubby --info=ALL"
      fi
    fi
  fi

  # Check common persisted source/generated configs as well; include BLS and EFI.
  for file in /etc/default/grub /boot/loader/entries/*.conf /boot/grub2/grub.cfg /boot/grub/grub.cfg /boot/efi/EFI/*/grub.cfg; do
    [ -r "$file" ] || continue
    [ "$file" = "/etc/default/grub" ] || persistent_source=true
    if cis_file_has_kernel_argument "$file" "selinux=0"; then
      bad_sources="$bad_sources $file"
    fi
  done

  if [ "$runtime_bad" = true ] || [ -n "$bad_sources" ]; then
    log_result "FAIL" "1.6.1.2 - Asegurar SELinux no deshabilitado en bootloader" "Se encontró el argumento activo selinux=0 en:${bad_sources:- configuración no identificada}." "Eliminar selinux=0 de la configuración/entrada de arranque correspondiente y validar los parámetros efectivos. No se modifica GRUB ni se reinicia el sistema desde este verificador." "$RED"
    return 1
  fi

  if [ "$runtime_available" != true ] || [ "$persistent_source" != true ]; then
    log_result "WARN" "1.6.1.2 - Asegurar SELinux no deshabilitado en bootloader" "Evidencia incompleta: kernel activo verificable=$runtime_available; configuración persistente de arranque verificable=$persistent_source." "Comprobar /proc/cmdline y las entradas efectivas con grubby --info=ALL o los archivos BLS/GRUB/EFI. No se concede PASS si no se puede revisar el kernel activo y al menos una fuente persistente." "$YELLOW"
    return 2
  fi

  log_result "PASS" "1.6.1.2 - Asegurar SELinux no deshabilitado en bootloader" "No se encontró selinux=0 en /proc/cmdline ni en las fuentes persistentes de arranque detectadas." "" "$GREEN"
  return 0
}

# ==============================================
# 1.6.1.3 - ASEGURAR POLITICA DE SELINUX CONFIGURADA
# ==============================================
check_selinux_policy() {
  if grep -q "^SELINUXTYPE=targeted" /etc/selinux/config 2>/dev/null; then
    log_result "PASS" "1.6.1.3 - Asegurar politica de SELinux configurada" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.6.1.3 - Asegurar politica de SELinux configurada" "SELINUXTYPE no es targeted" "Editar /etc/selinux/config y establecer: SELINUXTYPE=targeted. Reiniciar el sistema" "$RED"
  return 1
}

# ==============================================
# 1.6.1.4 - ASEGURAR MODO SELINUX NO DESHABILITADO
# ==============================================
check_selinux_mode() {
  local mode=$(getenforce 2>/dev/null)
  if [ "$mode" = "Enforcing" ] || [ "$mode" = "Permissive" ]; then
    log_result "PASS" "1.6.1.4 - Asegurar modo SELinux no deshabilitado" "Modo actual: $mode" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.6.1.4 - Asegurar modo SELinux no deshabilitado" "SELinux esta deshabilitado" "Editar /etc/selinux/config y establecer: SELINUX=permissive (o enforcing). Reiniciar el sistema" "$RED"
  return 1
}

# ==============================================
# 1.6.1.5 - ASEGURAR MODO SELINUX EN FORZOSO
# ==============================================
check_selinux_enforcing() {
  local mode=$(getenforce 2>/dev/null)
  if [ "$mode" = "Enforcing" ]; then
    log_result "PASS" "1.6.1.5 - Asegurar modo SELinux en forzoso" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "1.6.1.5 - Asegurar modo SELinux en forzoso" "Modo actual: $mode (deberia ser Enforcing)" "Cambiar a modo enforcing: setenforce 1 y editar /etc/selinux/config: SELINUX=enforcing" "$YELLOW"
  return 2
}

# ==============================================
# 1.6.1.6 - ASEGURAR NO HAY SERVICIOS SIN CONFINAR
# ==============================================
check_unconfined_services() {
  if ! ps -eZ 2>/dev/null | grep -q "unconfined_service_t"; then
    log_result "PASS" "1.6.1.6 - Asegurar no hay servicios sin confinar" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "1.6.1.6 - Asegurar no hay servicios sin confinar" "Se detectaron servicios sin confinar" "Investigar los procesos con contexto unconfined_service_t y crear politicas SELinux apropiadas" "$YELLOW"
  return 2
}

# ==============================================
# 1.6.1.7 - ASEGURAR SETROUBLESHOOT NO INSTALADO
# ==============================================
check_setroubleshoot() {
  if ! rpm -q setroubleshoot &>/dev/null; then
    log_result "PASS" "1.6.1.7 - Asegurar SETroubleshoot no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.6.1.7 - Asegurar SETroubleshoot no instalado" "setroubleshoot esta instalado" "Desinstalar: ${PKG_MANAGER} remove setroubleshoot -y" "$RED"
  return 1
}

# ==============================================
# 1.6.1.8 - ASEGURAR MCS TRANSLATION SERVICE NO INSTALADO
# ==============================================
check_mcstrans() {
  if ! rpm -q mcstrans &>/dev/null; then
    log_result "PASS" "1.6.1.8 - Asegurar mcstrans no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.6.1.8 - Asegurar mcstrans no instalado" "mcstrans esta instalado" "Desinstalar: ${PKG_MANAGER} remove mcstrans -y" "$RED"
  return 1
}

# ==============================================
# 1.7.1 - MENSAJE DEL DIA CONFIGURADO CORRECTAMENTE
# ==============================================
check_motd() {
  if [ -f /etc/motd ]; then
    if ! grep -q "\\\v\|\\\r\|\\\m\|\\\s" /etc/motd 2>/dev/null; then
      log_result "PASS" "1.7.1 - Mensaje del dia configurado correctamente" "" "" "$GREEN"
      return 0
    fi
  else
    log_result "PASS" "1.7.1 - Mensaje del dia configurado correctamente" "/etc/motd no existe" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.7.1 - Mensaje del dia configurado correctamente" "motd contiene informacion de version del SO" "Editar /etc/motd y eliminar referencias a \v, \r, \m, \s. Usar solo texto de advertencia" "$RED"
  return 1
}

# ==============================================
# 1.7.2 - BANNER DE LOGIN LOCAL CONFIGURADO
# ==============================================
check_issue() {
  if [ -f /etc/issue ]; then
    if ! grep -q "\\\v\|\\\r\|\\\m\|\\\s" /etc/issue 2>/dev/null; then
      log_result "PASS" "1.7.2 - Banner de login local configurado correctamente" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "1.7.2 - Banner de login local configurado correctamente" "/etc/issue contiene informacion de version del SO" "Editar /etc/issue y eliminar referencias a \v, \r, \m, \s. Usar texto de advertencia legal" "$RED"
  return 1
}

# ==============================================
# 1.7.3 - BANNER DE LOGIN REMOTO CONFIGURADO
# ==============================================
check_issue_net() {
  if [ -f /etc/issue.net ]; then
    if ! grep -q "\\\v\|\\\r\|\\\m\|\\\s" /etc/issue.net 2>/dev/null; then
      log_result "PASS" "1.7.3 - Banner de login remoto configurado correctamente" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "1.7.3 - Banner de login remoto configurado correctamente" "/etc/issue.net contiene informacion de version del SO" "Editar /etc/issue.net y eliminar referencias a \v, \r, \m, \s. Usar texto de advertencia legal" "$RED"
  return 1
}

# ==============================================
# 1.7.4 - PERMISOS EN /etc/motd
# ==============================================
check_motd_perms() {
  if [ -f /etc/motd ]; then
    local perms=$(stat -c "%a" /etc/motd 2>/dev/null)
    if [ "$perms" = "644" ]; then
      log_result "PASS" "1.7.4 - Permisos en /etc/motd configurados" "" "" "$GREEN"
      return 0
    fi
  else
    log_result "PASS" "1.7.4 - Permisos en /etc/motd configurados" "/etc/motd no existe" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "1.7.4 - Permisos en /etc/motd configurados" "Permisos de motd: $perms" "Ejecutar: chmod 644 /etc/motd y chown root:root /etc/motd" "$RED"
  return 1
}

# ==============================================
# 1.7.5 - PERMISOS EN /etc/issue
# ==============================================
check_issue_perms() {
  if [ -f /etc/issue ]; then
    local perms=$(stat -c "%a" /etc/issue 2>/dev/null)
    if [ "$perms" = "644" ]; then
      log_result "PASS" "1.7.5 - Permisos en /etc/issue configurados" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "1.7.5 - Permisos en /etc/issue configurados" "Permisos de issue: $perms" "Ejecutar: chmod 644 /etc/issue y chown root:root /etc/issue" "$RED"
  return 1
}

# ==============================================
# 1.7.6 - PERMISOS EN /etc/issue.net
# ==============================================
check_issue_net_perms() {
  if [ -f /etc/issue.net ]; then
    local perms=$(stat -c "%a" /etc/issue.net 2>/dev/null)
    if [ "$perms" = "644" ]; then
      log_result "PASS" "1.7.6 - Permisos en /etc/issue.net configurados" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "1.7.6 - Permisos en /etc/issue.net configurados" "Permisos de issue.net: $perms" "Ejecutar: chmod 644 /etc/issue.net y chown root:root /etc/issue.net" "$RED"
  return 1
}

# ==============================================
# 2.1.1 - ASEGURAR SINCRONIZACION DE TIEMPO EN USO
# ==============================================
check_ntpd_legacy() {
  local active_rc=0 enabled_rc=0 alias_rc=0 peers="" selected="" enabled_service="ntpd"
  if ! rpm -q ntp >/dev/null 2>&1; then
    log_result "FAIL" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "No está instalado chrony ni el cliente/daemon NTP legacy (paquete ntp)." "Instalar y configurar un servicio de sincronización de tiempo compatible con EL6; no instalar chrony a ciegas en esta generación." "$RED"
    return 1
  fi
  cis_service_is_active ntpd
  active_rc=$?
  if [ "$active_rc" -eq 2 ]; then
    log_result "WARN" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "ntp está instalado, pero no se pudo verificar el estado del daemon ntpd mediante SysV." "Revisar el servicio NTP y los logs de /var/log/messages." "$YELLOW"
    return 2
  fi
  if [ "$active_rc" -ne 0 ]; then
    log_result "FAIL" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "ntp está instalado, pero el daemon ntpd no está activo." "Revisar ntp.conf y el estado del servicio antes de iniciarlo; no forzar un salto de reloj durante la auditoría." "$RED"
    return 1
  fi
  if ! command -v ntpq >/dev/null 2>&1; then
    log_result "WARN" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "ntpd está activo, pero ntpq no está disponible para comprobar una fuente seleccionada." "Revisar ntpq -pn y confirmar que exista una fuente marcada con *." "$YELLOW"
    return 2
  fi
  peers="$(ntpq -pn 2>/dev/null)" || peers=""
  selected="$(printf '%s\n' "$peers" | awk '$1 ~ /^\*/ {print $1; exit}')"
  if [ -z "$selected" ]; then
    log_result "WARN" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "ntpd está activo, pero ntpq -pn no muestra una fuente seleccionada (*); no se puede confirmar sincronización." "Revisar conectividad, servidores de /etc/ntp.conf y ntpq -pn." "$YELLOW"
    return 2
  fi

  cis_service_is_enabled ntpd
  enabled_rc=$?
  if [ "$enabled_rc" -ne 0 ]; then
    # Some legacy deployments expose the SysV startup script as "ntp"
    # while the daemon process and service status are named "ntpd".
    cis_service_is_enabled ntp
    alias_rc=$?
    if [ "$alias_rc" -eq 0 ]; then
      enabled_rc=0
      enabled_service="ntp"
    elif [ "$enabled_rc" -eq 2 ] && [ "$alias_rc" -ne 2 ]; then
      enabled_rc="$alias_rc"
    fi
  fi

  if [ "$enabled_rc" -eq 2 ]; then
    log_result "WARN" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "ntpd está activo y tiene una fuente seleccionada ($selected), pero no se pudo verificar su habilitación al arranque." "Revisar chkconfig --list ntpd y chkconfig --list ntp." "$YELLOW"
    return 2
  fi
  if [ "$enabled_rc" -ne 0 ]; then
    log_result "FAIL" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "ntpd está activo y sincronizado con la fuente $selected, pero no se detectó habilitado ningún servicio SysV de NTP." "Verificar el nombre real de su script de inicio mediante chkconfig --list; no habilitar un servicio alternativo sin validar." "$RED"
    return 1
  fi
  log_result "PASS" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "ntpd activo, fuente seleccionada ($selected) y servicio SysV '$enabled_service' habilitado al arranque." "" "$GREEN"
  return 0
}

check_chrony() {
  local tracking="" stratum="" leap="" sources=""
  if [ "${CIS_OS_MAJOR:-0}" = "6" ]; then
    check_ntpd_legacy
    return $?
  fi
  if ! rpm -q chrony &>/dev/null; then
    log_result "FAIL" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "chrony no esta instalado" "Instalar chrony solo después de confirmar que no existe otro servicio NTP necesario." "$RED"
    return 1
  fi
  if ! command -v chronyc >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1; then
    log_result "WARN" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "chrony está instalado, pero no se dispone de las herramientas necesarias para comprobar servicio y estado." "Verificar manualmente systemctl status chronyd, chronyc tracking y chronyc sources -n." "$YELLOW"
    return 2
  fi
  if ! systemctl is-active --quiet chronyd 2>/dev/null; then
    log_result "FAIL" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "chronyd no está activo aunque el paquete está instalado." "Investigar el servicio y su configuración antes de reiniciarlo; los saltos de hora pueden afectar autenticación, certificados y logs." "$RED"
    return 1
  fi
  tracking="$(chronyc tracking 2>/dev/null)" || tracking=""
  sources="$(chronyc sources -n 2>/dev/null)" || sources=""
  stratum="$(printf '%s\n' "$tracking" | awk -F: '/^[[:space:]]*Stratum:/{gsub(/[[:space:]]/, "", $2); print $2; exit}')"
  leap="$(printf '%s\n' "$tracking" | awk -F: '/^[[:space:]]*Leap status:/{sub(/^[[:space:]]*/, "", $2); print $2; exit}')"
  if [ -z "$stratum" ] || [ -z "$leap" ] || ! [[ "$stratum" =~ ^[0-9]+$ ]]; then
    log_result "WARN" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "chronyd está activo, pero chronyc tracking no permitió validar la sincronización." "Revisar chronyc tracking, chronyc sources -n y los logs de chronyd." "$YELLOW"
    return 2
  fi
  if [ "$stratum" -ge 16 ] || [ "$leap" != "Normal" ] || ! printf '%s\n' "$sources" | awk '$1 ~ /^\^\*/ {found=1} END {exit(found ? 0 : 1)}'; then
    log_result "WARN" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "chronyd está activo, pero no hay fuente seleccionada válida (Stratum=$stratum; Leap status=$leap)." "Validar conectividad y fuentes NTP. No cambiar el servicio automáticamente desde esta auditoría." "$YELLOW"
    return 2
  fi
  log_result "PASS" "2.1.1 - Asegurar sincronizacion de tiempo en uso" "chronyd activo; fuente seleccionada, Stratum=$stratum y Leap status=$leap." "" "$GREEN"
  return 0
}

# ==============================================
# 2.2.1 - ASEGURAR X WINDOWS NO INSTALADO
# ==============================================
check_xwindow() {
  if ! rpm -q xorg-x11-server-common &>/dev/null; then
    log_result "PASS" "2.2.1 - Asegurar X Window System no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.1 - Asegurar X Window System no instalado" "Paquetes X Window estan instalados" "Desinstalar: ${PKG_MANAGER} remove xorg-x11-server-common -y" "$RED"
  return 1
}

# ==============================================
# 2.2.2 - ASEGURAR AVAHI NO INSTALADO
# ==============================================
check_avahi() {
  if ! rpm -q avahi &>/dev/null; then
    log_result "PASS" "2.2.2 - Asegurar Avahi Server no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.2 - Asegurar Avahi Server no instalado" "avahi esta instalado" "Desinstalar: ${PKG_MANAGER} remove avahi -y" "$RED"
  return 1
}

# ==============================================
# 2.2.3 - ASEGURAR CUPS NO INSTALADO
# ==============================================
check_cups() {
  if ! rpm -q cups &>/dev/null; then
    log_result "PASS" "2.2.3 - Asegurar CUPS no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.3 - Asegurar CUPS no instalado" "cups esta instalado" "Desinstalar: ${PKG_MANAGER} remove cups -y" "$RED"
  return 1
}

# ==============================================
# 2.2.4 - ASEGURAR DHCP SERVER NO INSTALADO
# ==============================================
check_dhcp() {
  if ! rpm -q dhcp-server &>/dev/null; then
    log_result "PASS" "2.2.4 - Asegurar DHCP Server no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.4 - Asegurar DHCP Server no instalado" "dhcp-server esta instalado" "Desinstalar: ${PKG_MANAGER} remove dhcp-server -y" "$RED"
  return 1
}

# ==============================================
# 2.2.5 - ASEGURAR DNS SERVER NO INSTALADO
# ==============================================
check_dns() {
  if ! rpm -q bind &>/dev/null; then
    log_result "PASS" "2.2.5 - Asegurar DNS Server no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.5 - Asegurar DNS Server no instalado" "bind esta instalado" "Desinstalar: ${PKG_MANAGER} remove bind -y" "$RED"
  return 1
}

# ==============================================
# 2.2.6 - ASEGURAR VSFTP SERVER NO INSTALADO
# ==============================================
check_vsftpd() {
  if ! rpm -q vsftpd &>/dev/null; then
    log_result "PASS" "2.2.6 - Asegurar VSFTP Server no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.6 - Asegurar VSFTP Server no instalado" "vsftpd esta instalado" "Desinstalar: ${PKG_MANAGER} remove vsftpd -y" "$RED"
  return 1
}

# ==============================================
# 2.2.7 - ASEGURAR TFTP SERVER NO INSTALADO
# ==============================================
check_tftp_server() {
  if ! rpm -q tftp-server &>/dev/null; then
    log_result "PASS" "2.2.7 - Asegurar TFTP Server no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.7 - Asegurar TFTP Server no instalado" "tftp-server esta instalado" "Desinstalar: ${PKG_MANAGER} remove tftp-server -y" "$RED"
  return 1
}

# ==============================================
# 2.2.8 - ASEGURAR WEB SERVER NO INSTALADO
# ==============================================
check_webserver() {
  if ! rpm -q httpd &>/dev/null && ! rpm -q nginx &>/dev/null; then
    log_result "PASS" "2.2.8 - Asegurar web server no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.8 - Asegurar web server no instalado" "httpd o nginx estan instalados" "Desinstalar: ${PKG_MANAGER} remove httpd nginx -y" "$RED"
  return 1
}

# ==============================================
# 2.2.9 - ASEGURAR IMAP Y POP3 NO INSTALADOS
# ==============================================
check_imap_pop3() {
  if ! rpm -q dovecot &>/dev/null && ! rpm -q cyrus-imapd &>/dev/null; then
    log_result "PASS" "2.2.9 - Asegurar servidor IMAP y POP3 no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.9 - Asegurar servidor IMAP y POP3 no instalado" "dovecot o cyrus-imapd estan instalados" "Desinstalar: ${PKG_MANAGER} remove dovecot cyrus-imapd -y" "$RED"
  return 1
}

# ==============================================
# 2.2.10 - ASEGURAR SAMBA NO INSTALADO
# ==============================================
check_samba() {
  if ! rpm -q samba &>/dev/null; then
    log_result "PASS" "2.2.10 - Asegurar Samba no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.10 - Asegurar Samba no instalado" "samba esta instalado" "Desinstalar: ${PKG_MANAGER} remove samba -y" "$RED"
  return 1
}

# ==============================================
# 2.2.11 - ASEGURAR HTTP PROXY NO INSTALADO
# ==============================================
check_squid() {
  if ! rpm -q squid &>/dev/null; then
    log_result "PASS" "2.2.11 - Asegurar HTTP Proxy Server no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.11 - Asegurar HTTP Proxy Server no instalado" "squid esta instalado" "Desinstalar: ${PKG_MANAGER} remove squid -y" "$RED"
  return 1
}

# ==============================================
# 2.2.12 - ASEGURAR NET-SNMP NO INSTALADO
# ==============================================
check_snmp() {
  if ! rpm -q net-snmp &>/dev/null; then
    log_result "PASS" "2.2.12 - Asegurar net-snmp no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.12 - Asegurar net-snmp no instalado" "net-snmp esta instalado" "Desinstalar: ${PKG_MANAGER} remove net-snmp -y" "$RED"
  return 1
}

# ==============================================
# 2.2.13 - ASEGURAR TELNET-SERVER NO INSTALADO
# ==============================================
check_telnet_server() {
  if ! rpm -q telnet-server &>/dev/null; then
    log_result "PASS" "2.2.13 - Asegurar telnet-server no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.13 - Asegurar telnet-server no instalado" "telnet-server esta instalado" "Desinstalar: ${PKG_MANAGER} remove telnet-server -y" "$RED"
  return 1
}

# ==============================================
# 2.2.14 - ASEGURAR DNSMASQ NO INSTALADO
# ==============================================
check_dnsmasq() {
  if ! rpm -q dnsmasq &>/dev/null; then
    log_result "PASS" "2.2.14 - Asegurar dnsmasq no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.14 - Asegurar dnsmasq no instalado" "dnsmasq esta instalado" "Desinstalar: ${PKG_MANAGER} remove dnsmasq -y" "$RED"
  return 1
}

# ==============================================
# 2.2.15 - ASEGURAR MTA EN MODO SOLO LOCAL
# ==============================================
check_mta_local() {
  local sockets="" remote=""
  if command -v ss >/dev/null 2>&1; then
    sockets="$(ss -lnt 2>/dev/null)" || sockets=""
  elif command -v netstat >/dev/null 2>&1; then
    sockets="$(netstat -lnt 2>/dev/null)" || sockets=""
  else
    log_result "WARN" "2.2.15 - Asegurar MTA configurado en modo solo local" "No se dispone de ss ni netstat; no se puede validar el bind del puerto 25." "Inspeccionar manualmente los sockets TCP en el puerto 25 y confirmar sus direcciones." "$YELLOW"
    return 2
  fi
  remote="$(printf '%s\n' "$sockets" | awk '
    /:25([[:space:]]|$)/ {
      local_addr=""
      for (i=1;i<=NF;i++) if ($i ~ /:25$/) { local_addr=$i; break }
      if (local_addr != "" && local_addr !~ /^(127\.|\[::1\]:|::1:|localhost:)/) print local_addr
    }')"
  if [ -z "$remote" ]; then
    log_result "PASS" "2.2.15 - Asegurar MTA configurado en modo solo local" "No se detectó listener TCP/25 en interfaces no-loopback por ss/netstat." "" "$GREEN"
    return 0
  fi
  log_result "WARN" "2.2.15 - Asegurar MTA configurado en modo solo local" "Listeners TCP/25 en direcciones no-loopback: $(printf '%s' "$remote" | tr '\n' ' ')." "Confirmar si el servidor necesita recibir correo desde otras máquinas; no cambiar inet_interfaces sin validar el flujo de correo." "$YELLOW"
  return 2
}

# ==============================================
# 2.2.16 - ASEGURAR NFS-UTILS NO INSTALADO O MASKED
# ==============================================
check_nfs() {
  if ! rpm -q nfs-utils &>/dev/null; then
    log_result "PASS" "2.2.16 - Asegurar nfs-utils no instalado o servicio masked" "" "" "$GREEN"
    return 0
  fi
  if systemctl is-enabled nfs-server 2>/dev/null | grep -q "masked"; then
    log_result "PASS" "2.2.16 - Asegurar nfs-utils no instalado o servicio masked" "nfs-server esta masked" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.16 - Asegurar nfs-utils no instalado o servicio masked" "nfs-utils instalado y nfs-server no masked" "Maskear el servicio: systemctl mask nfs-server" "$RED"
  return 1
}

# ==============================================
# 2.2.17 - ASEGURAR RPCBIND NO INSTALADO O MASKED
# ==============================================
check_rpcbind() {
  if ! rpm -q rpcbind &>/dev/null; then
    log_result "PASS" "2.2.17 - Asegurar rpcbind no instalado o servicios masked" "" "" "$GREEN"
    return 0
  fi
  if [ "${CIS_OS_MAJOR:-0}" = "6" ]; then
    local enabled_rc=0 active_rc=0
    cis_service_is_enabled rpcbind
    enabled_rc=$?
    cis_service_is_active rpcbind
    active_rc=$?
    if [ "$enabled_rc" -eq 1 ] && [ "$active_rc" -eq 1 ]; then
      log_result "PASS" "2.2.17 - Asegurar rpcbind no instalado o servicios masked" "rpcbind está instalado, pero el servicio SysV está detenido y deshabilitado al arranque." "" "$GREEN"
      return 0
    fi
    if [ "$enabled_rc" -eq 2 ] || [ "$active_rc" -eq 2 ]; then
      log_result "WARN" "2.2.17 - Asegurar rpcbind no instalado o servicios masked" "rpcbind está instalado y no se pudo verificar completamente su estado SysV." "Revisar chkconfig --list rpcbind y service rpcbind status." "$YELLOW"
      return 2
    fi
    log_result "FAIL" "2.2.17 - Asegurar rpcbind no instalado o servicios masked" "rpcbind SysV: enabled=$enabled_rc (0=sí, 1=no); active=$active_rc (0=sí, 1=no)." "Antes de detener/deshabilitar, confirmar si NFS u otras aplicaciones requieren RPC. Si no se necesita: service rpcbind stop y chkconfig rpcbind off." "$RED"
    return 1
  fi
  if ! command -v systemctl >/dev/null 2>&1; then
    log_result "WARN" "2.2.17 - Asegurar rpcbind no instalado o servicios masked" "rpcbind está instalado pero systemctl no está disponible; no se pueden verificar servicio y socket." "En plataformas legacy, revisar manualmente el servicio/socket rpcbind y su configuración de inicio." "$YELLOW"
    return 2
  fi
  local service_state="" socket_state=""
  service_state="$(systemctl is-enabled rpcbind.service 2>/dev/null || true)"
  socket_state="$(systemctl is-enabled rpcbind.socket 2>/dev/null || true)"
  if [ "$service_state" = "masked" ] && { [ "$socket_state" = "masked" ] || [ "$socket_state" = "not-found" ] || [ -z "$socket_state" ]; }; then
    log_result "PASS" "2.2.17 - Asegurar rpcbind no instalado o servicios masked" "rpcbind.service=$service_state; rpcbind.socket=${socket_state:-no definido}." "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.2.17 - Asegurar rpcbind no instalado o servicios masked" "rpcbind.service=${service_state:-no definido}; rpcbind.socket=${socket_state:-no definido}; el servicio debe estar masked si el paquete se conserva." "Antes de enmascarar, confirmar si el servidor necesita NFS/RPC: hacerlo puede interrumpir montajes o aplicaciones dependientes. No se aplica automáticamente desde el verificador." "$RED"
  return 1
}

# ==============================================
# 2.3.1 - ASEGURAR CLIENTE TELNET NO INSTALADO
# ==============================================
check_telnet_client() {
  if ! rpm -q telnet &>/dev/null; then
    log_result "PASS" "2.3.1 - Asegurar cliente telnet no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.3.1 - Asegurar cliente telnet no instalado" "telnet esta instalado" "Desinstalar: ${PKG_MANAGER} remove telnet -y" "$RED"
  return 1
}

# ==============================================
# 2.3.2 - ASEGURAR CLIENTE LDAP NO INSTALADO
# ==============================================
check_ldap_client() {
  if ! rpm -q openldap-clients &>/dev/null; then
    log_result "PASS" "2.3.2 - Asegurar cliente LDAP no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.3.2 - Asegurar cliente LDAP no instalado" "openldap-clients esta instalado" "Desinstalar: ${PKG_MANAGER} remove openldap-clients -y" "$RED"
  return 1
}

# ==============================================
# 2.3.3 - ASEGURAR CLIENTE TFTP NO INSTALADO
# ==============================================
check_tftp_client() {
  if ! rpm -q tftp &>/dev/null; then
    log_result "PASS" "2.3.3 - Asegurar cliente TFTP no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.3.3 - Asegurar cliente TFTP no instalado" "tftp esta instalado" "Desinstalar: ${PKG_MANAGER} remove tftp -y" "$RED"
  return 1
}

# ==============================================
# 2.3.4 - ASEGURAR CLIENTE FTP NO INSTALADO
# ==============================================
check_ftp_client() {
  if ! rpm -q ftp &>/dev/null; then
    log_result "PASS" "2.3.4 - Asegurar cliente FTP no instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "2.3.4 - Asegurar cliente FTP no instalado" "ftp esta instalado" "Desinstalar: ${PKG_MANAGER} remove ftp -y" "$RED"
  return 1
}

# ==============================================
# 3.1.3 - ASEGURAR TIPC DESHABILITADO
# ==============================================
check_tipc() {
  local module="tipc"
  local proc_modules="${CIS_MODULE_PROC:-/proc/modules}"
  local sys_module_root="${CIS_MODULE_SYSROOT:-/sys/module}"
  local simulation=""
  local simulation_rc=0
  local runtime_loaded=0
  local install_blocked=0
  local blacklist_effective=0

  # /sys/module also detects a module built into the kernel, which does not
  # appear in /proc/modules. A module merely present under /lib/modules is
  # not considered loaded or enabled.
  if [ -d "$sys_module_root/$module" ]; then
    runtime_loaded=1
  fi
  if [ -r "$proc_modules" ] && awk -v module="$module" '$1 == module { found=1 } END { exit(found ? 0 : 1) }' "$proc_modules"; then
    runtime_loaded=1
  fi

  if [ "$runtime_loaded" -eq 1 ]; then
    log_result "FAIL" "3.1.3 - Asegurar TIPC deshabilitado" "TIPC está presente en el kernel activo; la configuración persistente no elimina un módulo ya cargado." "Investigar el servicio que lo utiliza y descargarlo en una ventana segura con: modprobe -r tipc" "$RED"
    return 1
  fi

  if ! command -v modprobe >/dev/null 2>&1; then
    log_result "WARN" "3.1.3 - Asegurar TIPC deshabilitado" "No se puede consultar la política efectiva: modprobe no está disponible." "Verificar kmod/modprobe y repetir la auditoría." "$YELLOW"
    return 2
  fi

  simulation="$(modprobe -n -v "$module" 2>&1)"
  simulation_rc=$?

  # modprobe -n prints the effective install command after resolving aliases
  # and dependencies. Both false and true are accepted as a no-op blocker.
  if printf '%s\n' "$simulation" | grep -Eq '^[[:space:]]*install[[:space:]]+(/bin/false|/usr/bin/false|/bin/true|/usr/bin/true)([[:space:]]|$)'; then
    install_blocked=1
  fi

  if modprobe -c 2>/dev/null | awk -v module="$module" '$1 == "blacklist" && $2 == module { found=1 } END { exit(found ? 0 : 1) }'; then
    blacklist_effective=1
  fi

  if [ "$install_blocked" -eq 1 ] && [ "$blacklist_effective" -eq 1 ]; then
    log_result "PASS" "3.1.3 - Asegurar TIPC deshabilitado" "El módulo no está cargado; modprobe aplica una regla install que bloquea su carga y una blacklist efectiva. La presencia de tipc.ko en disco no implica que esté habilitado." "" "$GREEN"
    return 0
  fi

  if printf '%s\n' "$simulation" | grep -Eqi 'Module tipc not found|FATAL: Module tipc not found|module tipc not found'; then
    log_result "PASS" "3.1.3 - Asegurar TIPC deshabilitado" "El módulo no está cargado y no está disponible en el árbol de módulos." "" "$GREEN"
    return 0
  fi

  if [ "$simulation_rc" -ne 0 ] && [ -z "$simulation" ]; then
    log_result "WARN" "3.1.3 - Asegurar TIPC deshabilitado" "modprobe no pudo determinar la política efectiva de TIPC." "Revisar modprobe -n -v tipc y modprobe -c." "$YELLOW"
    return 2
  fi

  log_result "FAIL" "3.1.3 - Asegurar TIPC deshabilitado" "TIPC no está cargado, pero la política efectiva está incompleta: install_blocked=$install_blocked; blacklist=$blacklist_effective." "Configurar install tipc /bin/false y blacklist tipc en /etc/modprobe.d/, ejecutar depmod y repetir la auditoría." "$RED"
  return 1
}

# ==============================================
# 3.4.1.1 - ASEGURAR NFTABLES INSTALADO
# ==============================================
check_nftables() {
  if [ "${CIS_OS_MAJOR:-0}" = "6" ]; then
    log_result "N/A" "3.4.1.1 - Asegurar nftables instalado" "CentOS/RHEL 6 utiliza el stack legacy de iptables; nftables no está disponible como paquete soportado en esta generación." "" "$BLUE"
    return 3
  fi
  if rpm -q nftables &>/dev/null; then
    log_result "PASS" "3.4.1.1 - Asegurar nftables instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "3.4.1.1 - Asegurar nftables instalado" "nftables no esta instalado" "Instalar nftables: ${PKG_MANAGER} install nftables -y" "$RED"
  return 1
}

# ==============================================
# 4.1.1.1 - ASEGURAR AUDITD INSTALADO
# ==============================================
check_auditd_installed() {
  if rpm -q audit &>/dev/null; then
    log_result "PASS" "4.1.1.1 - Asegurar auditd instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "4.1.1.1 - Asegurar auditd instalado" "audit no esta instalado" "Instalar audit: ${PKG_MANAGER} install audit -y" "$RED"
  return 1
}

# ==============================================
# 4.1.1.2 - ASEGURAR AUDITORIA EN PROCESOS PRE-AUDITD
# ==============================================
cis_grub_config_with_kernel_entries() {
  local candidate
  for candidate in /boot/grub2/grub.cfg /boot/grub/grub.cfg /boot/efi/EFI/*/grub.cfg; do
    [ -r "$candidate" ] || continue
    if awk '/^[ \t]*(linux|linuxefi|linux16)[ \t]+/ {found=1} END {exit(found ? 0 : 1)}' "$candidate" 2>/dev/null; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

# Checks every non-commented kernel entry in generated GRUB.
# 0 = all entries comply, 1 = at least one differs, 2 = inventory unavailable.
cis_grub_param_check() {
  local parameter="$1" expected="$2" comparison="$3" config=""
  config="$(cis_grub_config_with_kernel_entries)" || return 2
  awk -v parameter="$parameter" -v expected="$expected" -v comparison="$comparison" '
    function compliant(line, n, fields, i, token, value) {
      n=split(line, fields, /[ \t]+/)
      for (i=1; i<=n; i++) {
        if (fields[i] ~ ("^" parameter "=")) {
          token=fields[i]
          sub(/^[^=]*=/, "", token)
          value=token
          if (comparison == "exact" && value == expected) return 1
          if (comparison == "min" && value ~ /^[0-9]+$/ && value+0 >= expected+0) return 1
        }
      }
      return 0
    }
    /^[ \t]*#/ { next }
    /^[ \t]*(linux|linuxefi|linux16)[ \t]+/ {
      total++
      if (!compliant($0)) missing++
    }
    END {
      if (total == 0) exit 2
      if (missing > 0) exit 1
      exit 0
    }
  ' "$config"
}

check_audit_boot() {
  local runtime="unknown" persisted_rc=2

  if [ -r /proc/cmdline ]; then
    runtime="no"
    if awk '{
      n=split($0, a, /[ \t]+/)
      for (i=1; i<=n; i++) if (a[i] == "audit=1") found=1
    } END {exit(found ? 0 : 1)}' /proc/cmdline; then
      runtime="yes"
    fi
  fi

  cis_grub_param_check audit 1 exact
  persisted_rc=$?

  if [ "$runtime" = "yes" ] && [ "$persisted_rc" -eq 0 ]; then
    log_result "PASS" "4.1.1.2 - Asegurar auditoria de procesos previos a auditd" "audit=1 está activo en /proc/cmdline y en todas las entradas de kernel encontradas en la configuración GRUB generada." "" "$GREEN"
    return 0
  fi

  if [ "$runtime" = "no" ] && [ "$persisted_rc" -eq 1 ]; then
    log_result "FAIL" "4.1.1.2 - Asegurar auditoria de procesos previos a auditd" "audit=1 no está en el kernel activo y falta o difiere en una o más entradas de GRUB." "Agregar audit=1 a la configuración de arranque, regenerar GRUB y reiniciar solo en una ventana autorizada. Esta auditoría no modifica GRUB." "$RED"
    return 1
  fi

  log_result "WARN" "4.1.1.2 - Asegurar auditoria de procesos previos a auditd" "Evidencia desalineada o incompleta: audit=1 activo=$runtime; resultado GRUB=$persisted_rc (0=cumple, 1=ausente/diferente, 2=no verificable)." "Un parámetro presente solo en GRUB no aplica al kernel ya iniciado. Validar el archivo efectivo, regenerar GRUB si corresponde y reiniciar en ventana autorizada; no se hizo ningún cambio." "$YELLOW"
  return 2
}

# ==============================================
# 4.1.1.3 - ASEGURAR audit_backlog_limit SUFICIENTE
# ==============================================
check_audit_backlog() {
  local active="" active_source="" persisted_rc=2 value=""

  # Prefer auditctl's live kernel status; on legacy versions fall back to /proc/cmdline.
  if command -v auditctl >/dev/null 2>&1; then
    active="$(auditctl -s 2>/dev/null | awk '$1=="backlog_limit" && $2 ~ /^[0-9]+$/ {print $2; exit}')"
    if [[ "$active" =~ ^[0-9]+$ ]]; then active_source="auditctl -s"; fi
  fi
  if ! [[ "$active" =~ ^[0-9]+$ ]] && [ -r /proc/cmdline ]; then
    active="$(awk '{
      n=split($0, a, /[ \t]+/)
      for (i=1; i<=n; i++) if (a[i] ~ /^audit_backlog_limit=[0-9]+$/) {
        split(a[i], b, "="); value=b[2]
      }
    } END {if (value != "") print value}' /proc/cmdline)"
    if [[ "$active" =~ ^[0-9]+$ ]]; then active_source="/proc/cmdline"; fi
  fi

  cis_grub_param_check audit_backlog_limit 8192 min
  persisted_rc=$?

  if [[ "$active" =~ ^[0-9]+$ ]] && [ "$active" -ge 8192 ] && [ "$persisted_rc" -eq 0 ]; then
    log_result "PASS" "4.1.1.3 - Asegurar audit_backlog_limit suficiente" "Valor activo=$active (fuente: $active_source) y todas las entradas GRUB contienen audit_backlog_limit >=8192." "" "$GREEN"
    return 0
  fi

  value="$active"
  [ -n "$value" ] || value="no verificable"
  [ -n "$active_source" ] || active_source="no disponible"
  log_result "WARN" "4.1.1.3 - Asegurar audit_backlog_limit suficiente" "Valor activo=$value (fuente: $active_source); resultado GRUB=$persisted_rc (0=cumple, 1=ausente/insuficiente, 2=no verificable). No se concede PASS sin ambas evidencias." "Configurar audit_backlog_limit=8192 o superior en las entradas de arranque y reiniciar en una ventana autorizada. Un backlog mayor consume memoria; esta auditoría no modifica GRUB." "$YELLOW"
  return 2
}

# ==============================================
# 4.1.1.4 - ASEGURAR SERVICIO AUDITD HABILITADO
# ==============================================
check_auditd_enabled() {
  local enabled_rc=0 active_rc=0 mitigation=""
  cis_service_is_enabled auditd
  enabled_rc=$?
  cis_service_is_active auditd
  active_rc=$?
  if [ "$enabled_rc" -eq 2 ] || [ "$active_rc" -eq 2 ]; then
    log_result "WARN" "4.1.1.4 - Asegurar servicio auditd habilitado" "No se pudo verificar de forma fiable si auditd está activo y habilitado al arranque." "Revisar el servicio mediante systemd o SysV (chkconfig/service) según corresponda." "$YELLOW"
    return 2
  fi
  if [ "$enabled_rc" -eq 0 ] && [ "$active_rc" -eq 0 ]; then
    log_result "PASS" "4.1.1.4 - Asegurar servicio auditd habilitado" "auditd está activo y habilitado al arranque." "" "$GREEN"
    return 0
  fi
  if [ "${CIS_OS_MAJOR:-0}" = "6" ]; then
    mitigation="Revisar reglas y política de auditoría; habilitar al arranque con chkconfig auditd on y arrancar con service auditd start en una ventana autorizada."
  else
    mitigation="Habilitar/iniciar auditd con systemctl enable --now auditd tras validar la política de auditoría."
  fi
  log_result "FAIL" "4.1.1.4 - Asegurar servicio auditd habilitado" "auditd: enabled=$enabled_rc (0=sí, 1=no); active=$active_rc (0=sí, 1=no)." "$mitigation" "$RED"
  return 1
}

# ==============================================
# 4.1.2.1 - ASEGURAR TAMAÑO DE LOGS DE AUDITORIA
# ==============================================
check_audit_log_size() {
  local value=""
  value="$(awk -F= '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ {next}
    {
      key=$1; gsub(/[[:space:]]/, "", key)
      if (key=="max_log_file") {
        v=$2; sub(/[[:space:]]*#.*/, "", v); gsub(/[[:space:]]/, "", v); current=v
      }
    }
    END {print current}
  ' /etc/audit/auditd.conf 2>/dev/null)"

  if [[ "$value" =~ ^[0-9]+$ ]] && [ "$value" -gt 0 ]; then
    log_result "PASS" "4.1.2.1 - Asegurar tamaño de logs de auditoria configurado" "max_log_file=$value MB es una directiva activa, numérica y mayor que cero. El tamaño debe dimensionarse de acuerdo con la tasa de eventos y el espacio disponible." "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.2.1 - Asegurar tamaño de logs de auditoria configurado" "max_log_file activo no existe o no es un entero positivo (valor detectado: ${value:-no definido}); una directiva comentada no cuenta." "Definir max_log_file como entero positivo según el volumen de eventos y la capacidad de /var/log/audit. Un valor pequeño aumenta la rotación; uno demasiado alto requiere más espacio." "$YELLOW"
  return 2
}

# ==============================================
# 4.1.2.2 - ASEGURAR LOGS NO ELIMINADOS AUTOMATICAMENTE
# ==============================================
# Check the local seven-day cleanup policy. It does not rotate auditd.
# A daily scheduler is required because this helper only prunes closed files.
cis_audit_cron_ready() {
  if command -v systemctl >/dev/null 2>&1; then
    systemctl is-active --quiet crond.service &&
      systemctl is-enabled crond.service >/dev/null 2>&1
    return $?
  fi
  command -v service >/dev/null 2>&1 || return 1
  service crond status >/dev/null 2>&1 || return 1
  command -v chkconfig >/dev/null 2>&1 || return 1
  chkconfig --list crond 2>/dev/null | grep -Eq '3:on.*5:on'
}

audit_time_retention_ready() {
  local script="/etc/cron.daily/orangebox-audit-logrotate"
  [ -f "$script" ] && [ -x "$script" ] && [ ! -L "$script" ] || return 1
  cis_audit_cron_ready || return 1
  grep -Fq '# ORANGEBOX_AUDIT_LOG_RETENTION' "$script" &&
    grep -Eq '^KEEP_DAYS=7$' "$script" &&
    grep -Fq "audit\\.log\\.[0-9]+" "$script" &&
    grep -Fq 'audit.log.orangebox.*.gz' "$script" &&
    grep -Fq -- '-delete' "$script" &&
    ! grep -Fq 'auditd rotate' "$script" &&
    ! grep -Eq '(^|[[:space:]])gzip([[:space:]]|$)' "$script"
}

audit_legacy_time_rotation_present() {
  local script="/etc/cron.daily/orangebox-audit-logrotate"
  [ -f "$script" ] && [ -x "$script" ] &&
    grep -Fq '# ORANGEBOX_AUDIT_LOG_ROTATION' "$script" &&
    grep -Eq '^KEEP_DAYS=7$' "$script"
}

check_audit_log_keep() {
  local action=""
  action="$(awk -F= '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    {
      key=$1; gsub(/[[:space:]]/, "", key)
      if (key == "max_log_file_action") {
        value=$2; sub(/[[:space:]]*#.*/, "", value)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
        current=tolower(value)
      }
    }
    END { print current }
  ' /etc/audit/auditd.conf 2>/dev/null)"

  if audit_time_retention_ready; then
    log_result "WARN" "4.1.2.2 - Retención local temporal de logs de auditoría (política OrangeBox)" "La tarea diaria conserva la rotación nativa de auditd y elimina solo generaciones audit.log.N y archivos OrangeBox heredados con más de siete días. max_log_file_action=$action. Esto no equivale a keep_logs." "Mantener esta excepción documentada y asegurar la retención centralizada de eventos en Wazuh antes de purgar archivos locales." "$YELLOW"
    return 2
  fi

  if audit_legacy_time_rotation_present; then
    log_result "WARN" "4.1.2.2 - Política heredada de rotación/retención auditd" "Se detectó el helper OrangeBox anterior, que forzaba rotación diaria y compresión. Actualícelo con logrotate-hardening.sh --fix para conservar la rotación nativa y aplicar limpieza por antigüedad." "Revisar crond y ejecutar logrotate-hardening.sh --fix; confirmar que max_log_file_action conserva la política local requerida." "$YELLOW"
    return 2
  fi

  if [ "$action" = "keep_logs" ]; then
    log_result "PASS" "4.1.2.2 - Asegurar logs de auditoria no eliminados automaticamente" "max_log_file_action=keep_logs y no se detecta una tarea local OrangeBox que purgue los archivos." "" "$GREEN"
    return 0
  fi

  [ -n "$action" ] || action="no definido"
  log_result "FAIL" "4.1.2.2 - Asegurar logs de auditoria no eliminados automaticamente" "max_log_file_action=$action; no se encontró keep_logs ni la política local de retención de siete días." "Configurar keep_logs para retención indefinida, o instalar la política local OrangeBox de siete días con logrotate-hardening.sh --fix." "$RED"
  return 1
}

# ==============================================
# 4.1.2.3 - ASEGURAR SISTEMA DESHABILITADO CUANDO LOGS LLENOS
# ==============================================
check_audit_full_action() {
  local full_action="" error_action=""
  full_action="$(awk -F= '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ {next}
    {key=$1; gsub(/[[:space:]]/, "", key); if(key=="disk_full_action"){v=$2; sub(/[[:space:]]*#.*/, "", v); gsub(/[[:space:]]/, "", v); current=v}}
    END{print current}
  ' /etc/audit/auditd.conf 2>/dev/null)"
  error_action="$(awk -F= '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ {next}
    {key=$1; gsub(/[[:space:]]/, "", key); if(key=="disk_error_action"){v=$2; sub(/[[:space:]]*#.*/, "", v); gsub(/[[:space:]]/, "", v); current=v}}
    END{print current}
  ' /etc/audit/auditd.conf 2>/dev/null)"

  case "$full_action" in single|halt) ;; *) full_action="" ;; esac
  case "$error_action" in single|halt) ;; *) error_action="" ;; esac
  if [ -n "$full_action" ] && [ -n "$error_action" ]; then
    log_result "PASS" "4.1.2.3 - Asegurar sistema deshabilitado cuando logs llenos" "disk_full_action=$full_action; disk_error_action=$error_action. Ambas acciones impiden continuar en modo normal cuando auditd no puede registrar eventos." "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.2.3 - Asegurar sistema deshabilitado cuando logs llenos" "Acciones activas detectadas: disk_full_action=${full_action:-no válida/no definida}, disk_error_action=${error_action:-no válida/no definida}." "Definir disk_full_action y disk_error_action como single o halt según la política de recuperación. single interrumpe servicios multiusuario y requiere recuperación administrativa; halt detiene el host y puede provocar una interrupción completa." "$YELLOW"
  return 2
}

# ==============================================
# 4.1.3.1 - AUDITAR CAMBIOS EN SUDOERS (CORREGIDO)
# ==============================================
check_audit_sudoers() {
  local found=0

  if grep -r "^-w.*sudoers.*-k scope" /etc/audit/rules.d/ 2>/dev/null | grep -q "scope"; then
    found=1
  fi
  if grep -r "^-w.*sudoers.d.*-k scope" /etc/audit/rules.d/ 2>/dev/null | grep -q "scope"; then
    found=1
  fi
  if grep -q "^-w.*sudoers.*-k scope" /etc/audit/audit.rules 2>/dev/null; then
    found=1
  fi
  if grep -q "^-w.*sudoers.d.*-k scope" /etc/audit/audit.rules 2>/dev/null; then
    found=1
  fi

  if [ $found -eq 1 ]; then
    log_result "PASS" "4.1.3.1 - Asegurar cambios en sudoers auditados" "Reglas encontradas en archivos de configuracion" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.3.1 - Asegurar cambios en sudoers auditados" "Reglas de auditoria para sudoers no encontradas" "Agregar reglas: -w /etc/sudoers -p wa -k scope y -w /etc/sudoers.d -p wa -k scope a /etc/audit/rules.d/. Cargar: augenrules --load" "$YELLOW"
  return 2
}

# ==============================================
# 4.1.3.2 - AUDITAR ACCIONES COMO OTRO USUARIO (CORREGIDO)
# ==============================================
check_audit_user_emulation() {
  local found=0

  if grep -r "user_emulation" /etc/audit/rules.d/ 2>/dev/null | grep -q "user_emulation"; then
    found=1
  fi
  if grep -q "user_emulation" /etc/audit/audit.rules 2>/dev/null; then
    found=1
  fi

  if [ $found -eq 1 ]; then
    log_result "PASS" "4.1.3.2 - Asegurar acciones como otro usuario auditadas" "Reglas encontradas en archivos de configuracion" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.3.2 - Asegurar acciones como otro usuario auditadas" "Reglas de auditoria para execve no encontradas" "Agregar reglas para execve con archivos b32 y b64. Cargar: augenrules --load" "$YELLOW"
  return 2
}

# ==============================================
# 4.1.3.4 - AUDITAR MODIFICACIONES DE FECHA Y HORA
# ==============================================
check_audit_time() {
  if auditctl -l 2>/dev/null | grep -q "time-change"; then
    log_result "PASS" "4.1.3.4 - Asegurar modificaciones de fecha/hora auditadas" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.3.4 - Asegurar modificaciones de fecha/hora auditadas" "Regla time-change no encontrada" "Agregar reglas para adjtimex, settimeofday, clock_settime y /etc/localtime. Cargar: augenrules --load" "$YELLOW"
  return 2
}

# ==============================================
# 4.1.3.5 - AUDITAR MODIFICACIONES DE RED
# ==============================================
check_audit_network() {
  if auditctl -l 2>/dev/null | grep -q "system-locale"; then
    log_result "PASS" "4.1.3.5 - Asegurar modificaciones de red auditadas" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.3.5 - Asegurar modificaciones de red auditadas" "Regla system-locale no encontrada" "Agregar reglas para sethostname, setdomainname y archivos de red. Cargar: augenrules --load" "$YELLOW"
  return 2
}

# ==============================================
# 4.1.3.8 - AUDITAR MODIFICACIONES DE USUARIO/Grupo
# ==============================================
check_audit_identity() {
  if auditctl -l 2>/dev/null | grep -q "identity"; then
    log_result "PASS" "4.1.3.8 - Asegurar modificaciones de usuario/grupo auditadas" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.3.8 - Asegurar modificaciones de usuario/grupo auditadas" "Regla identity no encontrada" "Agregar reglas para archivos /etc/group, /etc/passwd, /etc/gshadow, /etc/shadow, /etc/security/opasswd. Cargar: augenrules --load" "$YELLOW"
  return 2
}

# ==============================================
# 4.1.3.10 - AUDITAR MONTADAS DE FILESYSTEM
# ==============================================
check_audit_mounts() {
  if auditctl -l 2>/dev/null | grep -q "mounts"; then
    log_result "PASS" "4.1.3.10 - Asegurar montadas de filesystem auditadas" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.3.10 - Asegurar montadas de filesystem auditadas" "Regla mounts no encontrada" "Agregar reglas para syscall mount. Cargar: augenrules --load" "$YELLOW"
  return 2
}

# ==============================================
# 4.1.3.11 - AUDITAR INICIO DE SESION
# ==============================================
check_audit_session() {
  if auditctl -l 2>/dev/null | grep -q "session"; then
    log_result "PASS" "4.1.3.11 - Asegurar informacion de sesion auditada" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.3.11 - Asegurar informacion de sesion auditada" "Regla session no encontrada" "Agregar reglas para archivos utmp, wtmp, btmp. Cargar: augenrules --load" "$YELLOW"
  return 2
}

# ==============================================
# 4.1.3.12 - AUDITAR EVENTOS DE LOGIN/LOGOUT
# ==============================================
check_audit_logins() {
  if auditctl -l 2>/dev/null | grep -q "logins"; then
    log_result "PASS" "4.1.3.12 - Asegurar eventos de login/logout auditados" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.3.12 - Asegurar eventos de login/logout auditados" "Regla logins no encontrada" "Agregar reglas para /var/log/lastlog y /var/run/faillock. Cargar: augenrules --load" "$YELLOW"
  return 2
}

# ==============================================
# 4.1.3.13 - AUDITAR ELIMINACION DE ARCHIVOS
# ==============================================
check_audit_delete() {
  if auditctl -l 2>/dev/null | grep -q "delete"; then
    log_result "PASS" "4.1.3.13 - Asegurar eliminacion de archivos auditada" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.3.13 - Asegurar eliminacion de archivos auditada" "Regla delete no encontrada" "Agregar reglas para syscalls unlink, unlinkat, rename, renameat. Cargar: augenrules --load" "$YELLOW"
  return 2
}

# ==============================================
# 4.1.3.14 - AUDITAR MODIFICACIONES DE SELINUX
# ==============================================
check_audit_mac() {
  if auditctl -l 2>/dev/null | grep -q "MAC-policy"; then
    log_result "PASS" "4.1.3.14 - Asegurar modificaciones de MAC auditadas" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.3.14 - Asegurar modificaciones de MAC auditadas" "Regla MAC-policy no encontrada" "Agregar reglas para /etc/selinux y /usr/share/selinux. Cargar: augenrules --load" "$YELLOW"
  return 2
}

# ==============================================
# 4.1.3.19 - AUDITAR CARGA/DESCARGA DE MODULOS
# ==============================================
check_audit_modules() {
  if auditctl -l 2>/dev/null | grep -q "modules"; then
    log_result "PASS" "4.1.3.19 - Asegurar carga/descarga de modulos auditada" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.3.19 - Asegurar carga/descarga de modulos auditada" "Regla modules no encontrada" "Agregar reglas para init_module, finit_module, delete_module y /usr/bin/kmod. Cargar: augenrules --load" "$YELLOW"
  return 2
}

# ==============================================
# 4.1.3.20 - ASEGURAR CONFIGURACION DE AUDITORIA INMUTABLE
# ==============================================
check_audit_immutable() {
  if auditctl -s 2>/dev/null | grep -q "enabled 2"; then
    log_result "PASS" "4.1.3.20 - Asegurar configuracion de auditoria inmutable" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.3.20 - Asegurar configuracion de auditoria inmutable" "Auditoria no en modo inmutable" "Agregar '-e 2' al final del archivo de reglas de auditoria. Requiere reinicio para aplicar" "$YELLOW"
  return 2
}

# ==============================================
# 5.1.1 - ASEGURAR SERVICIO CRON HABILITADO
# ==============================================

# ==============================================
# CONTROL COMPLEMENTARIO - AVISO CUANDO EL ESPACIO DE AUDIT ES BAJO
# ==============================================
check_audit_low_space_warning() {
  local space_left="" admin_space_left="" space_action="" admin_action="" mail_acct=""
  local space_num="" admin_num="" good=true

  space_left="$(awk -F= '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {k=$1; gsub(/[[:space:]]/, "", k); if(k=="space_left"){v=$2; sub(/[[:space:]]*#.*/, "", v); gsub(/[[:space:]]/, "", v); current=v}} END{print current}' /etc/audit/auditd.conf 2>/dev/null)"
  admin_space_left="$(awk -F= '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {k=$1; gsub(/[[:space:]]/, "", k); if(k=="admin_space_left"){v=$2; sub(/[[:space:]]*#.*/, "", v); gsub(/[[:space:]]/, "", v); current=v}} END{print current}' /etc/audit/auditd.conf 2>/dev/null)"
  space_action="$(awk -F= '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {k=$1; gsub(/[[:space:]]/, "", k); if(k=="space_left_action"){v=$2; sub(/[[:space:]]*#.*/, "", v); gsub(/[[:space:]]/, "", v); current=v}} END{print current}' /etc/audit/auditd.conf 2>/dev/null)"
  admin_action="$(awk -F= '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {k=$1; gsub(/[[:space:]]/, "", k); if(k=="admin_space_left_action"){v=$2; sub(/[[:space:]]*#.*/, "", v); gsub(/[[:space:]]/, "", v); current=v}} END{print current}' /etc/audit/auditd.conf 2>/dev/null)"
  mail_acct="$(awk -F= '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {k=$1; gsub(/[[:space:]]/, "", k); if(k=="action_mail_acct"){v=$2; sub(/[[:space:]]*#.*/, "", v); gsub(/[[:space:]]/, "", v); current=v}} END{print current}' /etc/audit/auditd.conf 2>/dev/null)"

  case "$space_left" in *%) space_num="${space_left%%%}";; *) space_num="$space_left";; esac
  case "$admin_space_left" in *%) admin_num="${admin_space_left%%%}";; *) admin_num="$admin_space_left";; esac
  [[ "$space_num" =~ ^[0-9]+$ ]] && [ "$space_num" -gt 0 ] || good=false
  [[ "$admin_num" =~ ^[0-9]+$ ]] && [ "$admin_num" -gt 0 ] || good=false
  if [[ "$space_num" =~ ^[0-9]+$ ]] && [[ "$admin_num" =~ ^[0-9]+$ ]] && [ "$admin_num" -ge "$space_num" ]; then good=false; fi
  case "$space_action" in email|exec) ;; *) good=false ;; esac
  [ "$admin_action" = single ] || good=false
  [ -n "$mail_acct" ] || good=false

  if $good; then
    log_result "PASS" "4.1.2.4 - Asegurar advertencia cuando el espacio de audit es bajo" "space_left=$space_left; space_left_action=$space_action; admin_space_left=$admin_space_left; admin_space_left_action=$admin_action; action_mail_acct=$mail_acct." "" "$GREEN"
    return 0
  fi
  log_result "WARN" "4.1.2.4 - Asegurar advertencia cuando el espacio de audit es bajo" "Configuración incompleta/incoherente: space_left=${space_left:-no definido}, space_left_action=${space_action:-no definido}, admin_space_left=${admin_space_left:-no definido}, admin_space_left_action=${admin_action:-no definido}, action_mail_acct=${mail_acct:-no definido}." "Configurar umbrales con admin_space_left menor que space_left; usar email/exec para advertir y admin_space_left_action=single para permitir recuperación. single interrumpe servicios y requiere acceso administrativo/console." "$YELLOW"
  return 2
}
check_cron_enabled() {
  local enabled_rc=0 active_rc=0 mitigation=""
  cis_service_is_enabled crond
  enabled_rc=$?
  cis_service_is_active crond
  active_rc=$?
  if [ "$enabled_rc" -eq 2 ] || [ "$active_rc" -eq 2 ]; then
    log_result "WARN" "5.1.1 - Asegurar servicio cron habilitado" "No se pudo verificar de forma fiable si crond está activo y habilitado al arranque." "Revisar systemctl status crond o, en SysV, chkconfig --list crond y service crond status." "$YELLOW"
    return 2
  fi
  if [ "$enabled_rc" -eq 0 ] && [ "$active_rc" -eq 0 ]; then
    log_result "PASS" "5.1.1 - Asegurar servicio cron habilitado" "crond está activo y habilitado al arranque." "" "$GREEN"
    return 0
  fi
  if [ "${CIS_OS_MAJOR:-0}" = "6" ]; then
    mitigation="Habilitar al arranque con chkconfig crond on e iniciar con service crond start, después de revisar los crontabs existentes."
  else
    mitigation="Habilitar/iniciar crond con systemctl enable --now crond después de revisar las tareas programadas."
  fi
  log_result "FAIL" "5.1.1 - Asegurar servicio cron habilitado" "crond: enabled=$enabled_rc (0=sí, 1=no); active=$active_rc (0=sí, 1=no)." "$mitigation" "$RED"
  return 1
}

# ==============================================
# 5.1.2 - PERMISOS EN /etc/crontab
# ==============================================
check_crontab_perms() {
  if [ -f /etc/crontab ]; then
    local perms=$(stat -c "%a" /etc/crontab 2>/dev/null)
    if [ "$perms" = "600" ]; then
      log_result "PASS" "5.1.2 - Asegurar permisos en /etc/crontab" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "5.1.2 - Asegurar permisos en /etc/crontab" "Permisos incorrectos" "Ejecutar: chmod 600 /etc/crontab && chown root:root /etc/crontab" "$RED"
  return 1
}

# ==============================================
# 5.1.3 - PERMISOS EN /etc/cron.hourly
# ==============================================
check_cron_hourly_perms() {
  if [ -d /etc/cron.hourly ]; then
    local perms=$(stat -c "%a" /etc/cron.hourly 2>/dev/null)
    if [ "$perms" = "700" ]; then
      log_result "PASS" "5.1.3 - Asegurar permisos en /etc/cron.hourly" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "5.1.3 - Asegurar permisos en /etc/cron.hourly" "Permisos incorrectos" "Ejecutar: chmod 700 /etc/cron.hourly && chown root:root /etc/cron.hourly" "$RED"
  return 1
}

# ==============================================
# 5.1.4 - PERMISOS EN /etc/cron.daily
# ==============================================
check_cron_daily_perms() {
  if [ -d /etc/cron.daily ]; then
    local perms=$(stat -c "%a" /etc/cron.daily 2>/dev/null)
    if [ "$perms" = "700" ]; then
      log_result "PASS" "5.1.4 - Asegurar permisos en /etc/cron.daily" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "5.1.4 - Asegurar permisos en /etc/cron.daily" "Permisos incorrectos" "Ejecutar: chmod 700 /etc/cron.daily && chown root:root /etc/cron.daily" "$RED"
  return 1
}

# ==============================================
# 5.1.5 - PERMISOS EN /etc/cron.weekly
# ==============================================
check_cron_weekly_perms() {
  if [ -d /etc/cron.weekly ]; then
    local perms=$(stat -c "%a" /etc/cron.weekly 2>/dev/null)
    if [ "$perms" = "700" ]; then
      log_result "PASS" "5.1.5 - Asegurar permisos en /etc/cron.weekly" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "5.1.5 - Asegurar permisos en /etc/cron.weekly" "Permisos incorrectos" "Ejecutar: chmod 700 /etc/cron.weekly && chown root:root /etc/cron.weekly" "$RED"
  return 1
}

# ==============================================
# 5.1.6 - PERMISOS EN /etc/cron.monthly
# ==============================================
check_cron_monthly_perms() {
  if [ -d /etc/cron.monthly ]; then
    local perms=$(stat -c "%a" /etc/cron.monthly 2>/dev/null)
    if [ "$perms" = "700" ]; then
      log_result "PASS" "5.1.6 - Asegurar permisos en /etc/cron.monthly" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "5.1.6 - Asegurar permisos en /etc/cron.monthly" "Permisos incorrectos" "Ejecutar: chmod 700 /etc/cron.monthly && chown root:root /etc/cron.monthly" "$RED"
  return 1
}

# ==============================================
# 5.1.7 - PERMISOS EN /etc/cron.d
# ==============================================
check_cron_d_perms() {
  if [ -d /etc/cron.d ]; then
    local perms=$(stat -c "%a" /etc/cron.d 2>/dev/null)
    if [ "$perms" = "700" ]; then
      log_result "PASS" "5.1.7 - Asegurar permisos en /etc/cron.d" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "5.1.7 - Asegurar permisos en /etc/cron.d" "Permisos incorrectos" "Ejecutar: chmod 700 /etc/cron.d && chown root:root /etc/cron.d" "$RED"
  return 1
}

# ==============================================
# 5.1.8 - ASEGURAR CRON RESTRINGIDO A USUARIOS AUTORIZADOS
# ==============================================
check_cron_restricted() {
  if [ ! -f /etc/cron.deny ] && [ -f /etc/cron.allow ]; then
    local perms=$(stat -c "%a" /etc/cron.allow 2>/dev/null)
    if [ "$perms" = "640" ]; then
      log_result "PASS" "5.1.8 - Asegurar cron restringido a usuarios autorizados" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "5.1.8 - Asegurar cron restringido a usuarios autorizados" "cron.allow no configurado correctamente" "Eliminar cron.deny, crear cron.allow con solo root, permisos 640" "$RED"
  return 1
}

# ==============================================
# 5.1.9 - ASEGURAR AT RESTRINGIDO A USUARIOS AUTORIZADOS
# ==============================================
check_at_restricted() {
  if [ ! -f /etc/at.deny ] && [ -f /etc/at.allow ]; then
    local perms=$(stat -c "%a" /etc/at.allow 2>/dev/null)
    if [ "$perms" = "640" ]; then
      log_result "PASS" "5.1.9 - Asegurar at restringido a usuarios autorizados" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "5.1.9 - Asegurar at restringido a usuarios autorizados" "at.allow no configurado correctamente" "Eliminar at.deny, crear at.allow con solo root, permisos 640" "$RED"
  return 1
}

# ==============================================
# 5.2.1 - PERMISOS EN /etc/ssh/sshd_config
# ==============================================
check_sshd_perms() {
  if [ -f /etc/ssh/sshd_config ]; then
    local perms=$(stat -c "%a" /etc/ssh/sshd_config 2>/dev/null)
    if [ "$perms" = "600" ]; then
      log_result "PASS" "5.2.1 - Asegurar permisos en /etc/ssh/sshd_config" "" "" "$GREEN"
      return 0
    fi
  fi
  log_result "FAIL" "5.2.1 - Asegurar permisos en /etc/ssh/sshd_config" "Permisos incorrectos" "Ejecutar: chmod 600 /etc/ssh/sshd_config && chown root:root /etc/ssh/sshd_config" "$RED"
  return 1
}

# ==============================================
# 5.2.4 - ACCESO SSH LIMITADO (CORREGIDO)
# ==============================================
check_ssh_access() {
  local allow_users=$(sshd -T 2>/dev/null | grep -i "allowusers" | awk '{$1=""; print $0}' | xargs)
  local allow_groups=$(sshd -T 2>/dev/null | grep -i "allowgroups" | awk '{$1=""; print $0}' | xargs)
  local deny_users=$(sshd -T 2>/dev/null | grep -i "denyusers" | awk '{$1=""; print $0}' | xargs)
  local deny_groups=$(sshd -T 2>/dev/null | grep -i "denygroups" | awk '{$1=""; print $0}' | xargs)

  if [ -n "$allow_users" ] || [ -n "$allow_groups" ] || [ -n "$deny_users" ] || [ -n "$deny_groups" ]; then
    log_result "PASS" "5.2.4 - Asegurar acceso SSH limitado" "Restricciones configuradas" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "5.2.4 - Asegurar acceso SSH limitado" "No hay restriccion de acceso configurada" "Agregar al /etc/ssh/sshd_config: AllowUsers usuario1 usuario2 o AllowGroups grupo. Reiniciar sshd" "$YELLOW"
  return 2
}

# ==============================================
# 5.2.5 - ASEGURAR LOGLEVEL DE SSH APROPIADO
# ==============================================
check_ssh_loglevel() {
  if sshd -T 2>/dev/null | grep -q "loglevel INFO\|loglevel VERBOSE"; then
    log_result "PASS" "5.2.5 - Asegurar LogLevel de SSH apropiado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.2.5 - Asegurar LogLevel de SSH apropiado" "LogLevel no es INFO o VERBOSE" "Configurar /etc/ssh/sshd_config: LogLevel VERBOSE. Reiniciar sshd" "$RED"
  return 1
}

# ==============================================
# 5.2.6 - ASEGURAR PAM HABILITADO EN SSH
# ==============================================
check_ssh_pam() {
  if sshd -T 2>/dev/null | grep -q "usepam yes"; then
    log_result "PASS" "5.2.6 - Asegurar PAM habilitado en SSH" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.2.6 - Asegurar PAM habilitado en SSH" "UsePAM no esta en yes" "Configurar /etc/ssh/sshd_config: UsePAM yes. Reiniciar sshd" "$RED"
  return 1
}

# ==============================================
# 5.2.7 - ASEGURAR LOGIN ROOT DESHABILITADO EN SSH
# ==============================================
check_ssh_root_login() {
  if sshd -T 2>/dev/null | grep -q "permitrootlogin no"; then
    log_result "PASS" "5.2.7 - Asegurar login root deshabilitado en SSH" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.2.7 - Asegurar login root deshabilitado en SSH" "PermitRootLogin no es no" "Configurar /etc/ssh/sshd_config: PermitRootLogin no. Reiniciar sshd" "$RED"
  return 1
}

# ==============================================
# 5.2.8 - ASEGURAR HOSTBASEDAUTHENTICATION DESHABILITADO
# ==============================================
check_ssh_hostbased() {
  if sshd -T 2>/dev/null | grep -q "hostbasedauthentication no"; then
    log_result "PASS" "5.2.8 - Asegurar HostbasedAuthentication deshabilitado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.2.8 - Asegurar HostbasedAuthentication deshabilitado" "HostbasedAuthentication no esta en no" "Configurar /etc/ssh/sshd_config: HostbasedAuthentication no. Reiniciar sshd" "$RED"
  return 1
}

# ==============================================
# 5.2.9 - ASEGURAR PERMITEMPTYPASSWORDS DESHABILITADO
# ==============================================
check_ssh_empty_pass() {
  if sshd -T 2>/dev/null | grep -q "permitemptypasswords no"; then
    log_result "PASS" "5.2.9 - Asegurar PermitEmptyPasswords deshabilitado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.2.9 - Asegurar PermitEmptyPasswords deshabilitado" "PermitEmptyPasswords no es no" "Configurar /etc/ssh/sshd_config: PermitEmptyPasswords no. Reiniciar sshd" "$RED"
  return 1
}

# ==============================================
# 5.2.10 - ASEGURAR PERMITUSERENVIRONMENT DESHABILITADO
# ==============================================
check_ssh_user_env() {
  if sshd -T 2>/dev/null | grep -q "permituserenvironment no"; then
    log_result "PASS" "5.2.10 - Asegurar PermitUserEnvironment deshabilitado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.2.10 - Asegurar PermitUserEnvironment deshabilitado" "PermitUserEnvironment no es no" "Configurar /etc/ssh/sshd_config: PermitUserEnvironment no. Reiniciar sshd" "$RED"
  return 1
}

# ==============================================
# 5.2.11 - ASEGURAR IGNORERHOSTS HABILITADO
# ==============================================
check_ssh_ignorerhosts() {
  if sshd -T 2>/dev/null | grep -q "ignorerhosts yes"; then
    log_result "PASS" "5.2.11 - Asegurar IgnoreRhosts habilitado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.2.11 - Asegurar IgnoreRhosts habilitado" "IgnoreRhosts no es yes" "Configurar /etc/ssh/sshd_config: IgnoreRhosts yes. Reiniciar sshd" "$RED"
  return 1
}

# ==============================================
# 5.2.12 - X11 FORWARDING (CORREGIDO)
# ==============================================
check_ssh_x11() {
  local x11=$(sshd -T 2>/dev/null | grep -i "x11forwarding" | awk '{print $2}')
  if [ "$x11" = "no" ]; then
    log_result "PASS" "5.2.12 - Asegurar X11 forwarding deshabilitado" "Valor actual: $x11" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.2.12 - Asegurar X11 forwarding deshabilitado" "X11Forwarding: $x11 (debe ser no)" "Configurar /etc/ssh/sshd_config: X11Forwarding no. Reiniciar sshd" "$RED"
  return 1
}

# ==============================================
# 5.2.13 - ASEGURAR ALLOWTCPFORWARDING DESHABILITADO
# ==============================================
check_ssh_tcp_forward() {
  if sshd -T 2>/dev/null | grep -q "allowtcpforwarding no"; then
    log_result "PASS" "5.2.13 - Asegurar AllowTcpForwarding deshabilitado" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "5.2.13 - Asegurar AllowTcpForwarding deshabilitado" "AllowTcpForwarding no es no" "Configurar /etc/ssh/sshd_config: AllowTcpForwarding no. Reiniciar sshd" "$YELLOW"
  return 2
}

# ==============================================
# 5.2.15 - ASEGURAR BANNER DE ADVERTENCIA SSH
# ==============================================
check_ssh_banner() {
  if sshd -T 2>/dev/null | grep -q "banner /etc/issue.net"; then
    log_result "PASS" "5.2.15 - Asegurar banner de advertencia SSH configurado" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "5.2.15 - Asegurar banner de advertencia SSH configurado" "Banner no configurado" "Configurar /etc/ssh/sshd_config: Banner /etc/issue.net. Crear banner si no existe" "$YELLOW"
  return 2
}

# ==============================================
# 5.2.16 - MAXAUTH TRIES 4 O MENOS (CORREGIDO)
# ==============================================
check_ssh_maxauth() {
  local maxauth=$(sshd -T 2>/dev/null | grep -i "maxauthtries" | awk '{print $2}')
  if [ -z "$maxauth" ]; then
    log_result "FAIL" "5.2.16 - Asegurar MaxAuthTries 4 o menos" "Parametro no configurado en sshd" "Configurar /etc/ssh/sshd_config: MaxAuthTries 4. Reiniciar sshd" "$RED"
    return 1
  fi
  if [ "$maxauth" -le 4 ]; then
    log_result "PASS" "5.2.16 - Asegurar MaxAuthTries 4 o menos" "MaxAuthTries: $maxauth" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.2.16 - Asegurar MaxAuthTries 4 o menos" "MaxAuthTries: $maxauth (debe ser <=4)" "Configurar /etc/ssh/sshd_config: MaxAuthTries 4. Reiniciar sshd" "$RED"
  return 1
}

# ==============================================
# 5.2.18 - ASEGURAR MAXSESSIONS 10 O MENOS
# ==============================================
check_ssh_maxsessions() {
  local maxsessions=$(sshd -T 2>/dev/null | grep -i "maxsessions" | awk '{print $2}')
  if [ -n "$maxsessions" ] && [ "$maxsessions" -le 10 ]; then
    log_result "PASS" "5.2.18 - Asegurar MaxSessions 10 o menos" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.2.18 - Asegurar MaxSessions 10 o menos" "MaxSessions: $maxsessions" "Configurar /etc/ssh/sshd_config: MaxSessions 10. Reiniciar sshd" "$RED"
  return 1
}

# ==============================================
# 5.2.19 - ASEGURAR LOGINGRACETIME UN MINUTO O MENOS
# ==============================================
check_ssh_grace_time() {
  local grace=$(sshd -T 2>/dev/null | grep -i "logingracetime" | awk '{print $2}')
  if [ -n "$grace" ] && [ "$grace" -le 60 ]; then
    log_result "PASS" "5.2.19 - Asegurar LoginGraceTime un minuto o menos" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.2.19 - Asegurar LoginGraceTime un minuto o menos" "LoginGraceTime: $grace" "Configurar /etc/ssh/sshd_config: LoginGraceTime 60. Reiniciar sshd" "$RED"
  return 1
}

# ==============================================
# 5.2.20 - TIMEOUT DE SESION SSH (CORREGIDO)
# ==============================================
check_ssh_idle_timeout() {
  local effective="" interval="" count="" os_major=""
  effective="$(sshd -T 2>/dev/null)" || effective=""
  interval="$(printf '%s\n' "$effective" | awk '$1=="clientaliveinterval"{print $2; exit}')"
  count="$(printf '%s\n' "$effective" | awk '$1=="clientalivecountmax"{print $2; exit}')"
  if [ -r /etc/os-release ]; then
    os_major="$(awk -F= '/^VERSION_ID=/{gsub(/"/, "", $2); split($2,v,"."); print v[1]; exit}' /etc/os-release)"
  elif [ -r /etc/redhat-release ]; then
    os_major="$(sed -nE 's/.*release[[:space:]]+([0-9]+).*/\1/p' /etc/redhat-release | head -1)"
  fi

  if ! [[ "$interval" =~ ^[0-9]+$ ]] || ! [[ "$count" =~ ^[0-9]+$ ]]; then
    log_result "WARN" "5.2.20 - Asegurar timeout de sesion SSH configurado" "sshd -T no entregó valores numéricos para ClientAliveInterval/ClientAliveCountMax." "Validar sshd -t y sshd -T; los valores no verificados no se consideran cumplimiento." "$YELLOW"
    return 2
  fi

  # OpenSSH 8.2+ uses ClientAliveCountMax=0 to disable disconnects, unlike older versions.
  if [[ "$os_major" =~ ^[0-9]+$ ]] && [ "$os_major" -ge 8 ]; then
    if [ "$interval" -gt 0 ] && [ "$interval" -le 300 ] && [ "$count" -ge 1 ] && [ "$count" -le 3 ]; then
      log_result "PASS" "5.2.20 - Asegurar timeout de sesion SSH configurado" "ClientAliveInterval=$interval; ClientAliveCountMax=$count; timeout efectivo en EL8+." "" "$GREEN"
      return 0
    fi
    log_result "WARN" "5.2.20 - Asegurar timeout de sesion SSH configurado" "Valores actuales: ClientAliveInterval=$interval ClientAliveCountMax=$count." "Mantener ClientAliveInterval entre 1 y 300 y ClientAliveCountMax entre 1 y 3 en EL8+; cero puede deshabilitar la terminación en OpenSSH moderno. Cambiarlo puede cerrar sesiones SSH inactivas." "$YELLOW"
    return 2
  fi

  if [ "$interval" -gt 0 ] && [ "$interval" -le 300 ] && [ "$count" -ge 0 ] && [ "$count" -le 3 ]; then
    log_result "PASS" "5.2.20 - Asegurar timeout de sesion SSH configurado" "ClientAliveInterval=$interval; ClientAliveCountMax=$count; valores dentro del rango legacy." "" "$GREEN"
    return 0
  fi
  log_result "WARN" "5.2.20 - Asegurar timeout de sesion SSH configurado" "Valores actuales: ClientAliveInterval=$interval ClientAliveCountMax=$count." "Validar los valores permitidos para la versión OpenSSH instalada; cambiar el timeout puede cerrar sesiones SSH inactivas." "$YELLOW"
  return 2
}

# ==============================================
# 5.3.1 - ASEGURAR SUDO INSTALADO
# ==============================================
check_sudo_installed() {
  if rpm -q sudo &>/dev/null; then
    log_result "PASS" "5.3.1 - Asegurar sudo instalado" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.3.1 - Asegurar sudo instalado" "sudo no esta instalado" "Instalar sudo: ${PKG_MANAGER} install sudo -y" "$RED"
  return 1
}

# ==============================================
# 5.3.2 - ASEGURAR COMANDOS SUDO USAN PTY
# ==============================================
check_sudo_pty() {
  if grep -q "Defaults use_pty" /etc/sudoers /etc/sudoers.d/* 2>/dev/null; then
    log_result "PASS" "5.3.2 - Asegurar comandos sudo usan pty" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "5.3.2 - Asegurar comandos sudo usan pty" "Defaults use_pty no configurado" "Agregar 'Defaults use_pty' a /etc/sudoers con visudo" "$YELLOW"
  return 2
}

# ==============================================
# 5.3.3 - ASEGURAR ARCHIVO DE LOG DE SUDO
# ==============================================
check_sudo_logfile() {
  if grep -q "Defaults logfile=" /etc/sudoers /etc/sudoers.d/* 2>/dev/null; then
    log_result "PASS" "5.3.3 - Asegurar archivo de log de sudo existe" "" "" "$GREEN"
    return 0
  fi
  log_result "WARN" "5.3.3 - Asegurar archivo de log de sudo existe" "Defaults logfile no configurado" "Agregar 'Defaults logfile=\"/var/log/sudo.log\"' a /etc/sudoers con visudo" "$YELLOW"
  return 2
}

# ==============================================
# 5.3.6 - ASEGURAR TIMEOUT DE AUTENTICACION SUDO
# ==============================================
check_sudo_timeout() {
  local defs="" values=""
  defs="$(grep -hEv '^[[:space:]]*(#|$)' /etc/sudoers /etc/sudoers.d/* 2>/dev/null | grep -E '^[[:space:]]*Defaults([[:space:]]|$).*timestamp_timeout[[:space:]]*=' || true)"
  if [ -n "$defs" ]; then
    values="$(printf '%s\n' "$defs" | sed -nE 's/.*timestamp_timeout[[:space:]]*=[[:space:]]*(-?[0-9]+).*/\1/p')"
    if [ -n "$values" ] && ! printf '%s\n' "$values" | awk '$1 < -1 || $1 > 15 {bad=1} END {exit !bad}'; then
      log_result "PASS" "5.3.6 - Asegurar timeout de autenticacion sudo configurado" "Defaults activo con timestamp_timeout=$(printf '%s' "$values" | tr '\n' ' '); valores numéricos dentro del rango operativo revisado." "" "$GREEN"
      return 0
    fi
    log_result "WARN" "5.3.6 - Asegurar timeout de autenticacion sudo configurado" "Se detectó timestamp_timeout, pero no se pudo validar un valor numérico efectivo entre -1 y 15: $defs" "Validar sudo -V y la configuración efectiva; un timeout corto aumenta solicitudes de contraseña, uno muy largo prolonga la sesión privilegiada." "$YELLOW"
    return 2
  fi
  log_result "WARN" "5.3.6 - Asegurar timeout de autenticacion sudo configurado" "No hay una directiva activa Defaults timestamp_timeout detectada." "Configurar un límite apropiado (por ejemplo 5 minutos) mediante visudo después de validar los flujos administrativos." "$YELLOW"
  return 2
}

# ==============================================
# 5.3.7 - ASEGURAR ACCESO AL COMANDO SU RESTRINGIDO
# ==============================================
check_su_restricted() {
  if grep -q "pam_wheel.so" /etc/pam.d/su 2>/dev/null; then
    log_result "PASS" "5.3.7 - Asegurar acceso al comando su restringido" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.3.7 - Asegurar acceso al comando su restringido" "pam_wheel.so no configurado" "Descomentar en /etc/pam.d/su: auth required pam_wheel.so use_uid. Crear grupo wheel si no existe" "$RED"
  return 1
}

# ==============================================
# 5.5.1 - REQUISITOS DE CREACION DE CONTRASEÑAS
# ==============================================
check_password_requirements() {
  local os_major="" pam_lines="" minlen="" minclass="" token="" f
  if [ -r /etc/os-release ]; then
    os_major="$(awk -F= '/^VERSION_ID=/{gsub(/"/, "", $2); split($2,v,"."); print v[1]; exit}' /etc/os-release)"
  elif [ -r /etc/redhat-release ]; then
    os_major="$(sed -nE 's/.*release[[:space:]]+([0-9]+).*/\\1/p' /etc/redhat-release | head -1)"
  fi

  for f in /etc/pam.d/system-auth /etc/pam.d/password-auth; do
    [ -r "$f" ] || continue
    pam_lines="$(printf '%s\n%s' "$pam_lines" "$(grep -E '^[[:space:]]*password[[:space:]]+[^#].*pam_pwquality\\.so' "$f" 2>/dev/null || true)")"
  done

  minlen="$(awk -F= '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {key=$1; gsub(/[[:space:]]/, "", key); if (key=="minlen") {v=$2; gsub(/[[:space:]#].*/, "", v); value=v}} END{print value}' /etc/security/pwquality.conf 2>/dev/null)"
  minclass="$(awk -F= '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {key=$1; gsub(/[[:space:]]/, "", key); if (key=="minclass") {v=$2; gsub(/[[:space:]#].*/, "", v); value=v}} END{print value}' /etc/security/pwquality.conf 2>/dev/null)"

  token="$(printf '%s\n' "$pam_lines" | tr ' ' '\n' | awk -F= '$1=="minlen" && $2~/^[0-9]+$/ {v=$2} END{print v}')"
  [ -n "$token" ] && minlen="$token"
  token="$(printf '%s\n' "$pam_lines" | tr ' ' '\n' | awk -F= '$1=="minclass" && $2~/^[0-9]+$/ {v=$2} END{print v}')"
  [ -n "$token" ] && minclass="$token"

  if [[ "$os_major" =~ ^[0-9]+$ ]] && [ "$os_major" -le 6 ] && grep -Eq '^[[:space:]]*password[[:space:]]+[^#].*pam_cracklib\\.so' /etc/pam.d/system-auth /etc/pam.d/password-auth 2>/dev/null; then
    log_result "WARN" "5.5.1 - Requisitos de creacion de contraseñas configurados" "EL6 usa pam_cracklib; esta prueba de pwquality no valida sus parámetros equivalentes." "Revisar minlen, difok, retry, dcredit/ucredit/lcredit/ocredit y la pila PAM legacy sin editarla automáticamente." "$YELLOW"
    return 2
  fi

  if [ -z "$pam_lines" ]; then
    log_result "WARN" "5.5.1 - Requisitos de creacion de contraseñas configurados" "No se detectó pam_pwquality.so en líneas password activas; pwquality.conf por sí solo no demuestra que las reglas se apliquen." "Revisar authselect/PAM y habilitar la política mediante el mecanismo soportado por la distribución; una edición PAM incorrecta puede bloquear cambios de contraseña y accesos." "$YELLOW"
    return 2
  fi

  if [[ "$minlen" =~ ^[0-9]+$ ]] && [ "$minlen" -ge 14 ] &&
     [[ "$minclass" =~ ^[0-9]+$ ]] && [ "$minclass" -ge 4 ]; then
    log_result "PASS" "5.5.1 - Requisitos de creacion de contraseñas configurados" "pam_pwquality activo; minlen=$minlen y minclass=$minclass." "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.5.1 - Requisitos de creacion de contraseñas configurados" "pam_pwquality está activo, pero minlen=$minlen y/o minclass=$minclass no alcanzan el objetivo OrangeBox (minlen>=14, minclass>=4)." "Configurar minlen=14 y minclass=4 en /etc/security/pwquality.conf o en la directiva PAM efectiva. Esto afecta la creación/cambio de contraseñas nuevas; puede rechazar contraseñas débiles, pero no cambia las contraseñas existentes. No editar una pila authselect manualmente." "$RED"
  return 1
}

# ==============================================
# 5.5.2 - BLOQUEO POR INTENTOS FALLIDOS
# ==============================================
check_password_lockout() {
  local active="" f phase configured=""
  local has_preauth=false has_authfail=false has_account=false has_legacy=false
  local deny="" fail_interval="" unlock_time=""

  for f in /etc/pam.d/system-auth /etc/pam.d/password-auth; do
    [ -r "$f" ] || continue
    active="$(printf '%s\n%s' "$active" "$(grep -E '^[[:space:]]*(auth|account)[[:space:]]+[^#].*pam_(faillock|tally2)\\.so' "$f" 2>/dev/null || true)")"
  done

  printf '%s\n' "$active" | grep -Eq 'pam_faillock\\.so.*preauth|preauth.*pam_faillock\\.so' && has_preauth=true
  printf '%s\n' "$active" | grep -Eq 'pam_faillock\\.so.*authfail|authfail.*pam_faillock\\.so' && has_authfail=true
  printf '%s\n' "$active" | grep -Eq '^[[:space:]]*account[[:space:]].*pam_faillock\\.so' && has_account=true
  printf '%s\n' "$active" | grep -q 'pam_tally2\\.so' && has_legacy=true

  if [ -r /etc/security/faillock.conf ]; then
    deny="$(awk -F= '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {k=$1; gsub(/[[:space:]]/, "", k); if(k=="deny"){v=$2; gsub(/[[:space:]#]/, "", v); value=v}} END{print value}' /etc/security/faillock.conf)"
    fail_interval="$(awk -F= '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {k=$1; gsub(/[[:space:]]/, "", k); if(k=="fail_interval"){v=$2; gsub(/[[:space:]#]/, "", v); value=v}} END{print value}' /etc/security/faillock.conf)"
    unlock_time="$(awk -F= '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {k=$1; gsub(/[[:space:]]/, "", k); if(k=="unlock_time"){v=$2; gsub(/[[:space:]#]/, "", v); value=v}} END{print value}' /etc/security/faillock.conf)"
  fi
  for phase in deny fail_interval unlock_time; do
    configured="$(printf '%s\n' "$active" | tr ' ' '\n' | awk -F= -v k="$phase" '$1==k && $2~/^[0-9]+$/ {v=$2} END{print v}')"
    [ -n "$configured" ] || continue
    case "$phase" in
      deny) deny="$configured" ;;
      fail_interval) fail_interval="$configured" ;;
      unlock_time) unlock_time="$configured" ;;
    esac
  done

  if $has_preauth && $has_authfail && $has_account &&
     [[ "$deny" =~ ^[0-9]+$ ]] && [ "$deny" -eq 5 ] &&
     [[ "$fail_interval" =~ ^[0-9]+$ ]] && [ "$fail_interval" -eq 900 ] &&
     [[ "$unlock_time" =~ ^[0-9]+$ ]] && [ "$unlock_time" -eq 900 ]; then
    log_result "PASS" "5.5.2 - Bloqueo por intentos fallidos configurado" "pam_faillock tiene preauth/authfail/account y deny=5, fail_interval=900, unlock_time=900 explícitos." "" "$GREEN"
    return 0
  fi
  if $has_legacy; then
    log_result "WARN" "5.5.2 - Bloqueo por intentos fallidos configurado" "Se detectó pam_tally2 legacy; no se pudieron confirmar umbral, intervalo y desbloqueo con el perfil moderno." "Validar deny/fail-time/unlock_time y probar un procedimiento de recuperación. No editar PAM automáticamente: un orden incorrecto puede bloquear administradores." "$YELLOW"
    return 2
  fi
  if $has_preauth || $has_authfail || $has_account; then
    log_result "WARN" "5.5.2 - Bloqueo por intentos fallidos configurado" "Estado parcial o parámetros no verificables: preauth=$has_preauth authfail=$has_authfail account=$has_account deny=$deny fail_interval=$fail_interval unlock_time=$unlock_time." "Completar las tres fases y validar deny=5, fail_interval=900 y unlock_time=900 en /etc/security/faillock.conf o argumentos efectivos. Una política demasiado estricta puede bloquear cuentas; no se modifica PAM automáticamente." "$YELLOW"
    return 2
  fi
  log_result "FAIL" "5.5.2 - Bloqueo por intentos fallidos configurado" "No se encontró una configuración activa completa de pam_faillock/pam_tally2 en system-auth/password-auth." "Revisar el mecanismo de PAM de la distribución. Configurar lockout requiere validar authselect y el orden de reglas; una configuración incorrecta puede bloquear todos los accesos." "$RED"
  return 1
}

# ==============================================
# 5.5.3 - LIMITAR REUSO DE CONTRASEÑAS
# ==============================================
check_password_reuse() {
  local active="" f line module value remember=""
  for f in /etc/pam.d/system-auth /etc/pam.d/password-auth; do
    [ -r "$f" ] || continue
    active="$(printf '%s\n%s' "$active" "$(grep -E '^[[:space:]]*password[[:space:]]+[^#].*pam_(pwhistory|unix)\\.so' "$f" 2>/dev/null || true)")"
  done

  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case "$line" in *pam_pwhistory.so*) module="pam_pwhistory.so" ;; *pam_unix.so*) module="pam_unix.so" ;; *) continue ;; esac
    value="$(printf '%s\n' "$line" | tr ' ' '\n' | awk -F= '$1=="remember" && $2~/^[0-9]+$/ {v=$2} END{print v}')"
    if [[ "$value" =~ ^[0-9]+$ ]] && [ "$value" -ge 5 ]; then
      remember="$value"
      log_result "PASS" "5.5.3 - Reuso de contraseñas limitado" "Regla activa $module con remember=$remember." "" "$GREEN"
      return 0
    fi
  done <<< "$active"

  if [ -z "$active" ]; then
    log_result "WARN" "5.5.3 - Reuso de contraseñas limitado" "No se detectó una regla password activa de pam_pwhistory.so ni una opción remember en pam_unix.so." "Validar PAM/authselect; una directiva comentada no cuenta como control. Las modificaciones PAM automáticas pueden bloquear cambios de contraseña." "$YELLOW"
    return 2
  fi
  log_result "FAIL" "5.5.3 - Reuso de contraseñas limitado" "Se encontró un módulo de password activo, pero no una opción remember numérica >=5 (valor detectado: $remember)." "Configurar remember=5 o superior en una regla efectiva pam_pwhistory.so (preferido) o pam_unix.so según la plataforma. Impide reutilizar contraseñas anteriores; puede complicar el cambio y requiere validar el flujo PAM." "$RED"
  return 1
}

# ==============================================
# 5.5.4 - ALGORITMO DE HASH SHA-512
# ==============================================
check_password_hashing() {
  local current="" os_major=""
  current="$(awk '$1=="ENCRYPT_METHOD" {v=$2} END {print toupper(v)}' /etc/login.defs 2>/dev/null)"
  if [ -r /etc/os-release ]; then
    os_major="$(awk -F= '/^VERSION_ID=/{gsub(/"/, "", $2); split($2,v,"."); print v[1]; exit}' /etc/os-release)"
  elif [ -r /etc/redhat-release ]; then
    os_major="$(sed -nE 's/.*release[[:space:]]+([0-9]+).*/\1/p' /etc/redhat-release | head -1)"
  fi

  case "$os_major" in
    9|10)
      if [ "$current" = "YESCRYPT" ]; then
        log_result "PASS" "5.5.4 - Algoritmo de hash de contraseñas fuerte" "ENCRYPT_METHOD=yescrypt, recomendado para EL9/EL10." "" "$GREEN"
        return 0
      fi
      log_result "WARN" "5.5.4 - Algoritmo de hash de contraseñas fuerte" "ENCRYPT_METHOD=${current:-no definido}; revisar la política de hash moderna de la distribución, no asumir SHA512 universal." "Comprobar el default de la distribución antes de cambiar login.defs; no se edita PAM automáticamente." "$YELLOW"
      return 2
      ;;
    *)
      if [ "$current" = "SHA512" ]; then
        log_result "PASS" "5.5.4 - Algoritmo de hash de contraseñas fuerte" "ENCRYPT_METHOD=SHA512." "" "$GREEN"
        return 0
      fi
      log_result "WARN" "5.5.4 - Algoritmo de hash de contraseñas fuerte" "ENCRYPT_METHOD=${current:-no definido}." "En EL7/EL8 legacy suele usarse SHA512; verificar el algoritmo soportado por libcrypt y PAM antes de cambiarlo. No se reescriben hashes existentes." "$YELLOW"
      return 2
      ;;
  esac
}

# ==============================================
# 5.6.1.1 - EXPIRACION DE CONTRASEÑA 365 DIAS O MENOS
# ==============================================
check_password_expiration() {
  local max_days=$(grep "^PASS_MAX_DAYS" /etc/login.defs 2>/dev/null | awk '{print $2}')
  if [ -n "$max_days" ] && [ "$max_days" -le 365 ] && [ "$max_days" -gt 0 ]; then
    log_result "PASS" "5.6.1.1 - Expiracion de contraseña 365 dias o menos" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.6.1.1 - Expiracion de contraseña 365 dias o menos" "PASS_MAX_DAYS: $max_days" "Editar /etc/login.defs: PASS_MAX_DAYS 365. Aplicar a usuarios existentes con chage --maxdays 365" "$RED"
  return 1
}

# ==============================================
# 5.6.1.2 - DIAS MINIMOS ENTRE CAMBIOS DE CONTRASEÑA
# ==============================================
check_password_min_days() {
  local min_days=$(grep "^PASS_MIN_DAYS" /etc/login.defs 2>/dev/null | awk '{print $2}')
  if [ -n "$min_days" ] && [ "$min_days" -ge 7 ]; then
    log_result "PASS" "5.6.1.2 - Dias minimos entre cambios de contraseña 7 o mas" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.6.1.2 - Dias minimos entre cambios de contraseña 7 o mas" "PASS_MIN_DAYS: $min_days" "Editar /etc/login.defs: PASS_MIN_DAYS 7. Aplicar a usuarios existentes con chage --mindays 7" "$RED"
  return 1
}

# ==============================================
# 5.6.1.3 - DIAS DE ADVERTENCIA DE EXPIRACION
# ==============================================
check_password_warn_age() {
  local warn_age=$(grep "^PASS_WARN_AGE" /etc/login.defs 2>/dev/null | awk '{print $2}')
  if [ -n "$warn_age" ] && [ "$warn_age" -ge 7 ]; then
    log_result "PASS" "5.6.1.3 - Dias de advertencia de expiracion 7 o mas" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.6.1.3 - Dias de advertencia de expiracion 7 o mas" "PASS_WARN_AGE: $warn_age" "Editar /etc/login.defs: PASS_WARN_AGE 7. Aplicar a usuarios con chage --warndays 7" "$RED"
  return 1
}

# ==============================================
# 5.6.1.4 - BLOQUEO DE CUENTA INACTIVA 30 DIAS
# ==============================================
check_password_inactive() {
  local inactive=$(useradd -D 2>/dev/null | grep INACTIVE | cut -d= -f2)
  if [ -n "$inactive" ] && [ "$inactive" -le 30 ] && [ "$inactive" -ge 0 ]; then
    log_result "PASS" "5.6.1.4 - Bloqueo de cuenta inactiva 30 dias o menos" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "5.6.1.4 - Bloqueo de cuenta inactiva 30 dias o menos" "INACTIVE: $inactive" "Ejecutar: useradd -D -f 30. Aplicar a usuarios existentes con chage --inactive 30" "$RED"
  return 1
}

# ==============================================
# 6.1.1 - PERMISOS EN /etc/passwd
# ==============================================
check_passwd_perms() {
  local perms=$(stat -c "%a" /etc/passwd 2>/dev/null)
  if [ "$perms" = "644" ]; then
    log_result "PASS" "6.1.1 - Permisos en /etc/passwd configurados" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "6.1.1 - Permisos en /etc/passwd configurados" "Permisos: $perms" "Ejecutar: chmod 644 /etc/passwd && chown root:root /etc/passwd" "$RED"
  return 1
}

# ==============================================
# 6.1.2 - PERMISOS EN /etc/passwd-
# ==============================================
check_passwd_dash_perms() {
  if [ -f /etc/passwd- ]; then
    local perms=$(stat -c "%a" /etc/passwd- 2>/dev/null)
    if [ "$perms" = "644" ]; then
      log_result "PASS" "6.1.2 - Permisos en /etc/passwd- configurados" "" "" "$GREEN"
      return 0
    fi
  else
    log_result "PASS" "6.1.2 - Permisos en /etc/passwd- configurados" "Archivo no existe" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "6.1.2 - Permisos en /etc/passwd- configurados" "Permisos: $perms" "Ejecutar: chmod 644 /etc/passwd- && chown root:root /etc/passwd-" "$RED"
  return 1
}

# ==============================================
# 6.1.3 - PERMISOS EN /etc/group
# ==============================================
check_group_perms() {
  local perms=$(stat -c "%a" /etc/group 2>/dev/null)
  if [ "$perms" = "644" ]; then
    log_result "PASS" "6.1.3 - Permisos en /etc/group configurados" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "6.1.3 - Permisos en /etc/group configurados" "Permisos: $perms" "Ejecutar: chmod 644 /etc/group && chown root:root /etc/group" "$RED"
  return 1
}

# ==============================================
# 6.1.4 - PERMISOS EN /etc/group-
# ==============================================
check_group_dash_perms() {
  if [ -f /etc/group- ]; then
    local perms=$(stat -c "%a" /etc/group- 2>/dev/null)
    if [ "$perms" = "644" ]; then
      log_result "PASS" "6.1.4 - Permisos en /etc/group- configurados" "" "" "$GREEN"
      return 0
    fi
  else
    log_result "PASS" "6.1.4 - Permisos en /etc/group- configurados" "Archivo no existe" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "6.1.4 - Permisos en /etc/group- configurados" "Permisos: $perms" "Ejecutar: chmod 644 /etc/group- && chown root:root /etc/group-" "$RED"
  return 1
}

# ==============================================
# 6.1.5 - PERMISOS EN /etc/shadow
# ==============================================
check_shadow_perms() {
  local perms=$(stat -c "%a" /etc/shadow 2>/dev/null)
  if [ "$perms" = "0" ]; then
    log_result "PASS" "6.1.5 - Permisos en /etc/shadow configurados" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "6.1.5 - Permisos en /etc/shadow configurados" "Permisos: $perms" "Ejecutar: chmod 0000 /etc/shadow && chown root:root /etc/shadow" "$RED"
  return 1
}

# ==============================================
# 6.1.6 - PERMISOS EN /etc/shadow-
# ==============================================
check_shadow_dash_perms() {
  if [ -f /etc/shadow- ]; then
    local perms=$(stat -c "%a" /etc/shadow- 2>/dev/null)
    if [ "$perms" = "0" ]; then
      log_result "PASS" "6.1.6 - Permisos en /etc/shadow- configurados" "" "" "$GREEN"
      return 0
    fi
  else
    log_result "PASS" "6.1.6 - Permisos en /etc/shadow- configurados" "Archivo no existe" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "6.1.6 - Permisos en /etc/shadow- configurados" "Permisos: $perms" "Ejecutar: chmod 0000 /etc/shadow- && chown root:root /etc/shadow-" "$RED"
  return 1
}

# ==============================================
# 6.1.7 - PERMISOS EN /etc/gshadow
# ==============================================
check_gshadow_perms() {
  local perms=$(stat -c "%a" /etc/gshadow 2>/dev/null)
  if [ "$perms" = "0" ]; then
    log_result "PASS" "6.1.7 - Permisos en /etc/gshadow configurados" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "6.1.7 - Permisos en /etc/gshadow configurados" "Permisos: $perms" "Ejecutar: chmod 0000 /etc/gshadow && chown root:root /etc/gshadow" "$RED"
  return 1
}

# ==============================================
# 6.1.8 - PERMISOS EN /etc/gshadow-
# ==============================================
check_gshadow_dash_perms() {
  if [ -f /etc/gshadow- ]; then
    local perms=$(stat -c "%a" /etc/gshadow- 2>/dev/null)
    if [ "$perms" = "0" ]; then
      log_result "PASS" "6.1.8 - Permisos en /etc/gshadow- configurados" "" "" "$GREEN"
      return 0
    fi
  else
    log_result "PASS" "6.1.8 - Permisos en /etc/gshadow- configurados" "Archivo no existe" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "6.1.8 - Permisos en /etc/gshadow- configurados" "Permisos: $perms" "Ejecutar: chmod 0000 /etc/gshadow- && chown root:root /etc/gshadow-" "$RED"
  return 1
}

# ==============================================
# 6.2.1 - USO DE SHADOW PASSWORDS
# ==============================================
check_shadowed_passwords() {
  if grep -q "^[^:]*:[^x][^:]*:" /etc/passwd 2>/dev/null; then
    log_result "FAIL" "6.2.1 - Asegurar cuentas en /etc/passwd usan shadow passwords" "Algunas cuentas no usan shadow passwords" "Ejecutar: pwconv para convertir contraseñas a shadow" "$RED"
    return 1
  fi
  log_result "PASS" "6.2.1 - Asegurar cuentas en /etc/passwd usan shadow passwords" "" "" "$GREEN"
  return 0
}

# ==============================================
# 6.2.2 - CAMPOS DE CONTRASEÑA NO VACIOS EN /etc/shadow
# ==============================================
check_shadow_empty() {
  if grep -q "^[^:]*::" /etc/shadow 2>/dev/null; then
    log_result "FAIL" "6.2.2 - Asegurar campos de contraseña no vacios en /etc/shadow" "Cuentas con contraseña vacia encontradas" "Bloquear cuentas con contraseña vacia: passwd -l <usuario>" "$RED"
    return 1
  fi
  log_result "PASS" "6.2.2 - Asegurar campos de contraseña no vacios en /etc/shadow" "" "" "$GREEN"
  return 0
}

# ==============================================
# 6.2.9 - ROOT ES LA UNICA CUENTA CON UID 0 (CORREGIDO)
# ==============================================
check_unique_uid0() {
  local other_uids=$(grep -v "^root:" /etc/passwd 2>/dev/null | grep ":0:" | cut -d: -f1)
  local real_issues=""

  for user in $other_uids; do
    if ! is_system_account "$user"; then
      real_issues="$real_issues $user"
    fi
  done

  if [ -z "$real_issues" ]; then
    log_result "PASS" "6.2.9 - Asegurar root es la unica cuenta con UID 0" "" "" "$GREEN"
    return 0
  fi
  log_result "FAIL" "6.2.9 - Asegurar root es la unica cuenta con UID 0" "Otras cuentas con UID 0: $real_issues" "Revisar cuentas con UID 0 y cambiar su UID o eliminar la cuenta" "$RED"
  return 1
}

# ==============================================
# FUNCION PARA MOSTRAR RESUMEN FINAL
# ==============================================
show_final_summary() {
  local total=$TOTAL_TESTS applicable=$((TOTAL_TESTS - NOT_APPLICABLE)) percentage=0
  if [ "$applicable" -gt 0 ]; then
    percentage=$(((PASSED * 100 + applicable / 2) / applicable))
  fi

  # Escribir en pantalla y en log usando heredoc
  {
    echo -e "\n${GREEN}============================================${NC}"
    echo -e "${GREEN}  VERIFICACION CIS BENCHMARK COMPLETADA${NC}"
    echo -e "${GREEN}============================================${NC}"
    echo -e "\n${YELLOW}RESUMEN FINAL:${NC}"
    echo -e "  • Tests PASADOS: ${GREEN}${PASSED}${NC}"
    echo -e "  • Tests FALLADOS (CRITICOS): ${RED}${FAILED}${NC}"
    echo -e "  • Tests WARNING: ${YELLOW}${WARN}${NC}"
    echo -e "  • Tests N/A: ${BLUE}${NOT_APPLICABLE}${NC}"
    echo -e "  • Total tests: ${BLUE}${total}${NC} (${applicable} aplicables)"
    echo -e "\n${YELLOW}Porcentaje sobre controles aplicables (PASS / aplicables): ${GREEN}${percentage}%${NC}"
    echo -e "\n${YELLOW}RECOMENDACIONES GENERALES:${NC}"
    echo -e "  • Los tests en ${RED}ROJO${NC} requieren atencion inmediata - representan riesgos de seguridad"
    echo -e "  • Los tests en ${YELLOW}AMARILLO${NC} son mejorables - implementar segun politica"
    if [ "${REPORT_FILE}" = "/dev/null" ]; then
      echo -e "  • Reporte persistente deshabilitado para auditoría de solo lectura"
    else
      echo -e "  • Revise el reporte completo en: ${REPORT_FILE}"
      echo -e "${GREEN}  Reporte guardado en: ${REPORT_FILE}${NC}"
    fi
    echo -e "\n${GREEN}============================================${NC}"
    echo -e "${GREEN}  🌐 https://www.orangebox.cl${NC}"
    echo -e "${GREEN}  📺 https://www.youtube.com/@OrangeBoxLinux${NC}"
    echo -e "${GREEN}============================================${NC}"
  } | tee -a "$REPORT_FILE"
}

# ==============================================
# FUNCION PRINCIPAL
# ==============================================
main() {
  echo -e "${GREEN}============================================${NC}"
  echo -e "${GREEN}  Herramienta de Verificacion CIS Benchmark${NC}"
  echo -e "${GREEN}  RHEL/CentOS/Stream/Rocky/AlmaLinux/Oracle Linux 7-10${NC}"
  echo -e "${GREEN}============================================${NC}\n"

  detect_cis_profile
  echo -e "${YELLOW}[INFO] Perfil de referencia: $CIS_PROFILE${NC}"
  echo -e "${YELLOW}[INFO] Estado: $CIS_PROFILE_STATUS${NC}"
  echo -e "${YELLOW}[INFO] Se evalúa solo el subconjunto local; no se afirma cobertura total ni certificación CIS.${NC}\n"
  echo -e "${YELLOW}[INFO] Las etiquetas numéricas de los tests son referencias locales históricas; no se ha validado una equivalencia uno a uno con los IDs oficiales del perfil vigente. Consulte CIS-COVERAGE-MAP.md.${NC}\n"

  # Limpiar reporte anterior
  echo "CIS Benchmark Verification Report" >"$REPORT_FILE"
  echo "Fecha: $(date)" >>"$REPORT_FILE"
  echo "=============================================" >>"$REPORT_FILE"
  echo "" >>"$REPORT_FILE"

  # Detect and record the official reference, without overstating local coverage.
  echo "Perfil de referencia: $CIS_PROFILE" | tee -a "$REPORT_FILE"
  echo "Estado del mapa: $CIS_PROFILE_STATUS" | tee -a "$REPORT_FILE"
  echo "Cobertura: subconjunto local de controles OrangeBox; no es certificación ni porcentaje completo del benchmark CIS oficial." | tee -a "$REPORT_FILE"
  echo "IDs de tests: numeración local histórica; la equivalencia oficial por versión/perfil no está validada uno a uno. Ver CIS-COVERAGE-MAP.md." | tee -a "$REPORT_FILE"
  echo "" | tee -a "$REPORT_FILE"

  # Seccion 1.1 - Configuracion de Filesystem
  echo -e "\n${BLUE}=== Seccion 1.1 - Configuracion del Sistema de Archivos ===${NC}" | tee -a "$REPORT_FILE"
  run_test "1.1.1.1 - squashfs deshabilitado" check_squashfs
  run_test "1.1.1.2 - udf deshabilitado" check_udf
  run_test "1.1.2.1 - /tmp particion separada" check_tmp_partition
  run_test "1.1.2.2 - /tmp nodev" check_tmp_nodev
  run_test "1.1.2.3 - /tmp noexec" check_tmp_noexec
  run_test "1.1.2.4 - /tmp nosuid" check_tmp_nosuid
  run_test "1.1.3.1 - /var particion separada" check_var_partition
  run_test "1.1.3.2 - /var nodev" check_var_nodev
  run_test "1.1.3.3 - /var nosuid" check_var_nosuid
  run_test "1.1.4.1 - /var/tmp particion separada" check_var_tmp_partition
  run_test "1.1.4.2 - /var/tmp noexec" check_var_tmp_noexec
  run_test "1.1.4.3 - /var/tmp nosuid" check_var_tmp_nosuid
  run_test "1.1.4.4 - /var/tmp nodev" check_var_tmp_nodev
  run_test "1.1.5.1 - /var/log particion separada" check_var_log_partition
  run_test "1.1.5.2 - /var/log nodev" check_var_log_nodev
  run_test "1.1.5.3 - /var/log noexec" check_var_log_noexec
  run_test "1.1.5.4 - /var/log nosuid" check_var_log_nosuid
  run_test "1.1.6.1 - /var/log/audit particion separada" check_var_log_audit_partition
  run_test "1.1.6.2 - /var/log/audit noexec" check_var_log_audit_noexec
  run_test "1.1.6.3 - /var/log/audit nodev" check_var_log_audit_nodev
  run_test "1.1.6.4 - /var/log/audit nosuid" check_var_log_audit_nosuid
  run_test "1.1.7.1 - /home particion separada" check_home_partition
  run_test "1.1.7.2 - /home nodev" check_home_nodev
  run_test "1.1.7.3 - /home nosuid" check_home_nosuid
  run_test "1.1.8.1 - /dev/shm particion separada" check_dev_shm_partition
  run_test "1.1.8.2 - /dev/shm nodev" check_dev_shm_nodev
  run_test "1.1.8.3 - /dev/shm noexec" check_dev_shm_noexec
  run_test "1.1.8.4 - /dev/shm nosuid" check_dev_shm_nosuid
  run_test "1.1.9 - USB storage deshabilitado" check_usb_storage

  # Seccion 1.2 - Gestion de Paquetes
  echo -e "\n${BLUE}=== Seccion 1.2 - Gestion de Paquetes ===${NC}" | tee -a "$REPORT_FILE"
  run_test "1.2.2 - gpgcheck activado" check_gpgcheck

  # Seccion 1.3 - AIDE
  echo -e "\n${BLUE}=== Seccion 1.3 - AIDE ===${NC}" | tee -a "$REPORT_FILE"
  run_test "1.3.1 - AIDE instalado" check_aide
  run_test "1.3.2 - Verificacion periodica AIDE" check_aide_timer

  # Seccion 1.4 - Bootloader
  echo -e "\n${BLUE}=== Seccion 1.4 - Bootloader ===${NC}" | tee -a "$REPORT_FILE"
  run_test "1.4.1 - Contraseña de bootloader" check_grub_password
  run_test "1.4.2 - Permisos bootloader" check_grub_permissions

  # Seccion 1.5 - Core Dumps
  echo -e "\n${BLUE}=== Seccion 1.5 - Core Dumps ===${NC}" | tee -a "$REPORT_FILE"
  run_test "1.5.1 - Almacenamiento core dumps" check_coredump_storage
  run_test "1.5.2 - Backtraces core dumps" check_coredump_backtraces

  # Seccion 1.6 - SELinux
  echo -e "\n${BLUE}=== Seccion 1.6 - SELinux ===${NC}" | tee -a "$REPORT_FILE"
  run_test "1.6.1.1 - SELinux instalado" check_selinux_installed
  run_test "1.6.1.2 - SELinux habilitado en boot" check_selinux_bootloader
  run_test "1.6.1.3 - Politica SELinux" check_selinux_policy
  run_test "1.6.1.4 - Modo SELinux no deshabilitado" check_selinux_mode
  run_test "1.6.1.5 - Modo SELinux enforcing" check_selinux_enforcing
  run_test "1.6.1.6 - Servicios sin confinar" check_unconfined_services
  run_test "1.6.1.7 - SETroubleshoot" check_setroubleshoot
  run_test "1.6.1.8 - mcstrans" check_mcstrans

  # Seccion 1.7 - Banners de Advertencia
  echo -e "\n${BLUE}=== Seccion 1.7 - Banners de Advertencia ===${NC}" | tee -a "$REPORT_FILE"
  run_test "1.7.1 - MOTD configurado" check_motd
  run_test "1.7.2 - Banner local" check_issue
  run_test "1.7.3 - Banner remoto" check_issue_net
  run_test "1.7.4 - Permisos MOTD" check_motd_perms
  run_test "1.7.5 - Permisos issue" check_issue_perms
  run_test "1.7.6 - Permisos issue.net" check_issue_net_perms

  # Seccion 2.1 - Sincronizacion de Tiempo
  echo -e "\n${BLUE}=== Seccion 2.1 - Sincronizacion de Tiempo ===${NC}" | tee -a "$REPORT_FILE"
  run_test "2.1.1 - Sincronizacion de tiempo" check_chrony

  # Seccion 2.2 - Servicios Especiales
  echo -e "\n${BLUE}=== Seccion 2.2 - Servicios Especiales ===${NC}" | tee -a "$REPORT_FILE"
  run_test "2.2.1 - X Window" check_xwindow
  run_test "2.2.2 - Avahi" check_avahi
  run_test "2.2.3 - CUPS" check_cups
  run_test "2.2.4 - DHCP server" check_dhcp
  run_test "2.2.5 - DNS server" check_dns
  run_test "2.2.6 - VSFTP server" check_vsftpd
  run_test "2.2.7 - TFTP server" check_tftp_server
  run_test "2.2.8 - Web server" check_webserver
  run_test "2.2.9 - IMAP/POP3" check_imap_pop3
  run_test "2.2.10 - Samba" check_samba
  run_test "2.2.11 - HTTP proxy" check_squid
  run_test "2.2.12 - SNMP" check_snmp
  run_test "2.2.13 - Telnet server" check_telnet_server
  run_test "2.2.14 - dnsmasq" check_dnsmasq
  run_test "2.2.15 - MTA local" check_mta_local
  run_test "2.2.16 - NFS" check_nfs
  run_test "2.2.17 - rpcbind" check_rpcbind

  # Seccion 2.3 - Clientes
  echo -e "\n${BLUE}=== Seccion 2.3 - Clientes ===${NC}" | tee -a "$REPORT_FILE"
  run_test "2.3.1 - Telnet client" check_telnet_client
  run_test "2.3.2 - LDAP client" check_ldap_client
  run_test "2.3.3 - TFTP client" check_tftp_client
  run_test "2.3.4 - FTP client" check_ftp_client

  # Seccion 3.1 - Parametros de Red
  echo -e "\n${BLUE}=== Seccion 3.1 - Parametros de Red ===${NC}" | tee -a "$REPORT_FILE"
  run_test "3.1.3 - TIPC deshabilitado" check_tipc

  # Seccion 3.4 - Firewall
  echo -e "\n${BLUE}=== Seccion 3.4 - Firewall ===${NC}" | tee -a "$REPORT_FILE"
  run_test "3.4.1.1 - nftables instalado" check_nftables

  # Seccion 4.1 - Auditd
  echo -e "\n${BLUE}=== Seccion 4.1 - Auditd ===${NC}" | tee -a "$REPORT_FILE"
  run_test "4.1.1.1 - auditd instalado" check_auditd_installed
  run_test "4.1.1.2 - audit=1 en boot" check_audit_boot
  run_test "4.1.1.3 - audit_backlog_limit" check_audit_backlog
  run_test "4.1.1.4 - auditd habilitado" check_auditd_enabled
  run_test "4.1.2.1 - Tamano logs audit" check_audit_log_size
  run_test "4.1.2.2 - Logs no eliminados" check_audit_log_keep
  run_test "4.1.2.3 - Accion logs llenos" check_audit_full_action
  run_test "4.1.2.4 - Advertencia cuando espacio audit es bajo" check_audit_low_space_warning
  run_test "4.1.3.1 - audit sudoers" check_audit_sudoers
  run_test "4.1.3.2 - audit user emulation" check_audit_user_emulation
  run_test "4.1.3.4 - audit time changes" check_audit_time
  run_test "4.1.3.5 - audit network changes" check_audit_network
  run_test "4.1.3.8 - audit identity" check_audit_identity
  run_test "4.1.3.10 - audit mounts" check_audit_mounts
  run_test "4.1.3.11 - audit session" check_audit_session
  run_test "4.1.3.12 - audit logins" check_audit_logins
  run_test "4.1.3.13 - audit file deletion" check_audit_delete
  run_test "4.1.3.14 - audit MAC" check_audit_mac
  run_test "4.1.3.19 - audit modules" check_audit_modules
  run_test "4.1.3.20 - audit immutable" check_audit_immutable

  # Seccion 5.1 - Cron y At
  echo -e "\n${BLUE}=== Seccion 5.1 - Cron y At ===${NC}" | tee -a "$REPORT_FILE"
  run_test "5.1.1 - cron habilitado" check_cron_enabled
  run_test "5.1.2 - permisos crontab" check_crontab_perms
  run_test "5.1.3 - permisos cron.hourly" check_cron_hourly_perms
  run_test "5.1.4 - permisos cron.daily" check_cron_daily_perms
  run_test "5.1.5 - permisos cron.weekly" check_cron_weekly_perms
  run_test "5.1.6 - permisos cron.monthly" check_cron_monthly_perms
  run_test "5.1.7 - permisos cron.d" check_cron_d_perms
  run_test "5.1.8 - cron restringido" check_cron_restricted
  run_test "5.1.9 - at restringido" check_at_restricted

  # Seccion 5.2 - SSH
  echo -e "\n${BLUE}=== Seccion 5.2 - SSH ===${NC}" | tee -a "$REPORT_FILE"
  run_test "5.2.1 - permisos sshd_config" check_sshd_perms
  run_test "5.2.4 - acceso SSH limitado" check_ssh_access
  run_test "5.2.5 - LogLevel SSH" check_ssh_loglevel
  run_test "5.2.6 - PAM en SSH" check_ssh_pam
  run_test "5.2.7 - root login SSH" check_ssh_root_login
  run_test "5.2.8 - HostbasedAuthentication" check_ssh_hostbased
  run_test "5.2.9 - PermitEmptyPasswords" check_ssh_empty_pass
  run_test "5.2.10 - PermitUserEnvironment" check_ssh_user_env
  run_test "5.2.11 - IgnoreRhosts" check_ssh_ignorerhosts
  run_test "5.2.12 - X11 forwarding" check_ssh_x11
  run_test "5.2.13 - AllowTcpForwarding" check_ssh_tcp_forward
  run_test "5.2.15 - Banner SSH" check_ssh_banner
  run_test "5.2.16 - MaxAuthTries" check_ssh_maxauth
  run_test "5.2.18 - MaxSessions" check_ssh_maxsessions
  run_test "5.2.19 - LoginGraceTime" check_ssh_grace_time
  run_test "5.2.20 - Idle timeout" check_ssh_idle_timeout

  # Seccion 5.3 - Sudo
  echo -e "\n${BLUE}=== Seccion 5.3 - Sudo ===${NC}" | tee -a "$REPORT_FILE"
  run_test "5.3.1 - sudo instalado" check_sudo_installed
  run_test "5.3.2 - sudo use_pty" check_sudo_pty
  run_test "5.3.3 - sudo logfile" check_sudo_logfile
  run_test "5.3.6 - sudo timeout" check_sudo_timeout
  run_test "5.3.7 - su restringido" check_su_restricted

  # Seccion 5.5 - Politicas de Contraseñas
  echo -e "\n${BLUE}=== Seccion 5.5 - Politicas de Contraseñas ===${NC}" | tee -a "$REPORT_FILE"
  run_test "5.5.1 - requisitos contraseñas" check_password_requirements
  run_test "5.5.2 - lockout" check_password_lockout
  run_test "5.5.3 - reuso limitado" check_password_reuse
  run_test "5.5.4 - hash SHA-512" check_password_hashing

  # Seccion 5.6 - Expiracion de Contraseñas
  echo -e "\n${BLUE}=== Seccion 5.6 - Expiracion de Contraseñas ===${NC}" | tee -a "$REPORT_FILE"
  run_test "5.6.1.1 - expiracion 365 dias" check_password_expiration
  run_test "5.6.1.2 - dias minimos" check_password_min_days
  run_test "5.6.1.3 - dias advertencia" check_password_warn_age
  run_test "5.6.1.4 - bloqueo inactivo" check_password_inactive

  # Seccion 6.1 - Permisos de Archivos
  echo -e "\n${BLUE}=== Seccion 6.1 - Permisos de Archivos ===${NC}" | tee -a "$REPORT_FILE"
  run_test "6.1.1 - permisos passwd" check_passwd_perms
  run_test "6.1.2 - permisos passwd-" check_passwd_dash_perms
  run_test "6.1.3 - permisos group" check_group_perms
  run_test "6.1.4 - permisos group-" check_group_dash_perms
  run_test "6.1.5 - permisos shadow" check_shadow_perms
  run_test "6.1.6 - permisos shadow-" check_shadow_dash_perms
  run_test "6.1.7 - permisos gshadow" check_gshadow_perms
  run_test "6.1.8 - permisos gshadow-" check_gshadow_dash_perms

  # Seccion 6.2 - Cuentas de Usuario
  echo -e "\n${BLUE}=== Seccion 6.2 - Cuentas de Usuario ===${NC}" | tee -a "$REPORT_FILE"
  run_test "6.2.1 - shadow passwords" check_shadowed_passwords
  run_test "6.2.2 - sin contraseñas vacias" check_shadow_empty
  run_test "6.2.9 - UID 0 unico" check_unique_uid0

  show_final_summary
}

if [ "$EUID" -ne 0 ]; then
  echo -e "${RED}[!] Este script debe ejecutarse como root${NC}"
  exit 1
fi

main "$@"
