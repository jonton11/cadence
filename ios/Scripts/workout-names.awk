# HealthKit exposes a numeric Objective-C enum without display strings.
# Derive the names from the selected SDK so new sports require no app edits.
BEGIN { print "enum HealthKitWorkoutNames {\n    static let names: [UInt: String] = [" }
$1 ~ /^HKWorkoutActivityType[A-Z][a-zA-Z0-9]*$/ && $(NF-1) == "=" && $NF ~ /^[0-9]+,?$/ {
    name = $1
    sub(/^HKWorkoutActivityType/, "", name)
    id = $NF
    sub(/,$/, "", id)
    if (!seen[id]++) {
        printf "        %s: \"%s\",\n", id, name
        count++
    }
}
END {
    if (!count) {
        print "error: Cannot read HKWorkoutActivityType from " FILENAME > "/dev/stderr"
        exit 1
    }
    print "    ]\n}"
}
