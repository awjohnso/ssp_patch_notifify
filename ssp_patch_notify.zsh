#!/bin/zsh --no-rcs

vers="1.00"
Numb_Arguments=$#
argument_1="${1}"

function MY_VERSION()
{
	if [[ "$1" -eq 1 ]]; then
		case $2 in
			(-v|--version)
				/bin/echo "${vers}"
				exit 0
				;;
			(*)
				exit 0
				;;
		esac
	fi
}
MY_VERSION ${Numb_Arguments} ${argument_1}

	# If this run was triggered right at login (loginwindow session < 120s old),
	# wait 30 seconds so Wi-Fi/VPN and Self Service+ Agent finish initializing.
LOGIN_EPOCH=$( /usr/bin/stat -f "%B" /dev/console 2>/dev/null )
NOW_EPOCH=$(/bin/date +%s)
if [[ -n "${LOGIN_EPOCH}" && $((NOW_EPOCH - LOGIN_EPOCH)) -lt 120 ]]; then
    /bin/sleep 30
fi

	# Exit silently if no connection to Jamf Pro
if ! /usr/local/bin/jamf checkJSSConnection -retry 5 >/dev/null 2>&1; then
    exit 0
fi

SSP_APP="/Applications/Self Service.app"
SSP_BIN="/Applications/Self Service.app/Contents/MacOS/Self Service+"
SSP_DIR="${HOME}/Library/Application Support/Self Service+"
TMP_DIR="/tmp/ssp_check_$$"

[[ ! -d "${SSP_APP}" ]] && exit 0

get_ssp_pid() {
    /bin/ps -u "${UID}" -o pid=,comm= | /usr/bin/awk -v bin="${SSP_BIN}" '{pid=$1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, ""); if ($0 == bin) print pid}'
}

SSP_PID=$(get_ssp_pid)
SHOULD_QUIT=0

if [[ -n "${SSP_PID}" ]]; then
		# Check if Self Service+ is currently the frontmost active app
    FRONT_ASN=$(/usr/bin/lsappinfo front 2>/dev/null | /usr/bin/sed -E 's/^(ASN:0x[0-9a-fA-F]+-0x[0-9a-fA-F]+).*/\1/')
    SSP_ASN=$(/usr/bin/lsappinfo find "bundleid=com.jamf.selfserviceplus" 2>/dev/null | /usr/bin/sed -E 's/^(ASN:0x[0-9a-fA-F]+-0x[0-9a-fA-F]+).*/\1/')

    if [[ -n "${FRONT_ASN}" && "${FRONT_ASN}" != "${SSP_ASN}" ]]; then
			# App is idle in the background: restart hidden so it syncs NotificationPersist.sqlite
        /bin/kill "${SSP_PID}" 2>/dev/null
        /bin/sleep 2
        /usr/bin/open -g -j -a "${SSP_APP}"
        /bin/sleep 6
    fi
else
		# Not running at all: launch hidden in background, sync, and quit afterward
    SHOULD_QUIT=1
    /usr/bin/open -g -j -a "${SSP_APP}"
    /bin/sleep 6
fi

		# Copy database safely so we never lock or checkpoint the live WAL file
if [[ -d "${SSP_DIR}" ]]; then
    /bin/cp -r "${SSP_DIR}" "${TMP_DIR}" 2>/dev/null
fi

		# Quit Self Service+ GUI cleanly ONLY if it wasn't running before our script started
if [[ "${SHOULD_QUIT}" -eq 1 ]]; then
    SSP_PID=$(get_ssp_pid)
    [[ -n "${SSP_PID}" ]] && /bin/kill "${SSP_PID}" 2>/dev/null
fi

[[ ! -d "${TMP_DIR}" ]] && exit 0

	# Query all active Patch Policy rows
PATCH_ROWS=$( /usr/bin/sqlite3 -separator '|' "${TMP_DIR}/NotificationPersist.sqlite" "
SELECT ZID, ZADDITIONALINFO, ZCATEGORY
FROM ZNOTIFICATIONPERSIST
WHERE ZID LIKE 'OS_X_PATCH_POLICY_%';
" 2>/dev/null)

/bin/rm -rf "${TMP_DIR}"

[[ -z "${PATCH_ROWS}" ]] && exit 0

resolve_app_name() {
    case "$1" in
        612|216|191|375) /bin/echo "Firefox" ;;
        246|247|322)     /bin/echo "Google Chrome" ;;
        485|486|492)     /bin/echo "Brave Browser" ;;
        264|265|354)     /bin/echo "Zoom" ;;
        *)               /bin/echo "Application" ;;
    esac
}

typeset -U APP_LIST=()
while IFS='|' read -r r_id _; do
    p_id="${r_id##*_}"
    APP_LIST+=("$(resolve_app_name "$p_id")")
done <<< "${PATCH_ROWS}"

UNIQUE_COUNT=${#APP_LIST[@]}
FIRST_ROW=$( /bin/echo "${PATCH_ROWS}" | /usr/bin/head -n 1 )
RAW_ID=$( /bin/echo "${FIRST_ROW}" | /usr/bin/cut -d'|' -f1 )
VERSION_INFO=$( /bin/echo "${FIRST_ROW}" | /usr/bin/cut -d'|' -f2 | /usr/bin/tr -d '[]"' )
DEADLINE_INFO=$( /bin/echo "${FIRST_ROW}" | /usr/bin/cut -d'|' -f3 )
POLICY_ID="${RAW_ID##*_}"

APP_TITLE=$(resolve_app_name "${POLICY_ID}")

DETAIL_PARTS=()
[[ -n "${VERSION_INFO}" ]] && DETAIL_PARTS+=("(${VERSION_INFO})")
MSG_PREFIX="${APP_TITLE} ${DETAIL_PARTS[*]} is ready to install in Self Service."
[[ -n "${DEADLINE_INFO}" ]] && MSG_PREFIX="${MSG_PREFIX} ${DEADLINE_INFO}."

if [[ "${UNIQUE_COUNT}" -gt 1 ]]; then
    JOINED_APPS="${(j:, :)APP_LIST}"
    ALERT_TITLE="Application Updates Required (${UNIQUE_COUNT})"
    ALERT_MSG="Updates Required in Self Service for: ${JOINED_APPS}."
else
    ALERT_TITLE="${APP_TITLE} Update Required"
    ALERT_MSG="${MSG_PREFIX}"
fi

MGMT_ACTION="/Library/Application Support/JAMF/bin/Management Action.app/Contents/MacOS/Management Action"
if [[ -x "${MGMT_ACTION}" ]]; then
    "${MGMT_ACTION}" \
        -title "${ALERT_TITLE}" \
        -message "${ALERT_MSG}"
fi

exit 0
