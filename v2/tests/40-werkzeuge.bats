#!/usr/bin/env bats
# deploy-kit-v2-manifest und deploy-kit-v2-sign (laufen im Release-Workflow bzw. auf Hendriks Laptop).

load helpers

MAN="$DK_SRC/v2/bin/deploy-kit-v2-manifest"
SIGN="$DK_SRC/v2/bin/deploy-kit-v2-sign"

setup() {
  schluessel
  D="$BATS_TEST_TMPDIR/rel"; mkdir -p "$D"
  printf 'eins' > "$D/app.tar.gz"; printf 'zwei\n' > "$D/VERSION.txt"
}

@test "[manifest] kanonisch, alle Felder, not_after = created_at + 72 h" {
  SOURCE_DATE_EPOCH=1700000000 run "$MAN" demo v1.2.3 "$COMMIT" "$D/app.tar.gz" "$D/VERSION.txt"
  [ "$status" -eq 0 ]
  [ "$output" = "$(jq -S -c . <<< "$output")" ]
  jq -e --arg c "$COMMIT" '.format == "deploy-kit-v2" and .app == "demo" and .release == "v1.2.3" and .commit == $c
    and .created_at == "2023-11-14T22:13:20Z" and .not_after == "2023-11-17T22:13:20Z" and (has("rollback") | not)' <<< "$output"
  jq -e '.files == [{"name":"app.tar.gz","sha256":"'"$(sha256sum < "$D/app.tar.gz" | cut -d' ' -f1)"'","size":4},
                    {"name":"VERSION.txt","sha256":"'"$(sha256sum < "$D/VERSION.txt" | cut -d' ' -f1)"'","size":5}]' <<< "$output"
}
@test "[manifest] reproduzierbar und --rollback setzt rollback: true" {
  a="$(SOURCE_DATE_EPOCH=1700000000 "$MAN" demo v1.2.3 "$COMMIT" "$D/app.tar.gz")"
  b="$(SOURCE_DATE_EPOCH=1700000000 "$MAN" demo v1.2.3 "$COMMIT" "$D/app.tar.gz")"
  [ "$a" = "$b" ]
  "$MAN" --rollback demo v1.2.3 "$COMMIT" "$D/app.tar.gz" | jq -e '.rollback == true'
}
@test "[manifest] unzulässige Eingaben abgelehnt" {
  cp "$D/app.tar.gz" "$D/manifest.json"; cp "$D/app.tar.gz" "$D/-x"; cp "$D/app.tar.gz" "$D/a b"
  run "$MAN" Demo v1.2.3 "$COMMIT" "$D/app.tar.gz"; [ "$status" -eq 2 ]
  run "$MAN" demo 1.2.3 "$COMMIT" "$D/app.tar.gz"; [ "$status" -eq 2 ]
  run "$MAN" demo v1.2.3 abc "$D/app.tar.gz"; [ "$status" -eq 2 ]
  run "$MAN" demo v1.2.3 "$COMMIT"; [ "$status" -eq 2 ]
  run "$MAN" demo v1.2.3 "$COMMIT" "$D/manifest.json"; [ "$status" -eq 2 ]
  run "$MAN" demo v1.2.3 "$COMMIT" "$D/-x"; [ "$status" -eq 2 ]
  run "$MAN" demo v1.2.3 "$COMMIT" "$D/a b"; [ "$status" -eq 2 ]
  run "$MAN" demo v1.2.3 "$COMMIT" "$D/app.tar.gz" "$D/app.tar.gz"; [ "$status" -eq 2 ]
  run "$MAN" demo v1.2.3 "$COMMIT" "$D"; [ "$status" -eq 2 ]
}

@test "[sign] zeigt Angaben, signiert nach „ja“ im Namespace deploy-kit-v2@<app>" {
  "$MAN" demo v1.2.3 "$COMMIT" "$D/app.tar.gz" > "$D/manifest.json"
  run bash -c "echo ja | '$SIGN' '$D/manifest.json' '$K/signer'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"app:       demo"* && "$output" == *"release:   v1.2.3"* && "$output" == *"commit:    $COMMIT"* ]]
  [[ "$output" == *"not_after:"* && "$output" == *"app.tar.gz"* && "$output" == *"namespace: deploy-kit-v2@demo"* ]]
  echo "test-signer $(cat "$K/signer.pub")" > "$BATS_TEST_TMPDIR/as"
  ssh-keygen -Y verify -f "$BATS_TEST_TMPDIR/as" -I test-signer -n deploy-kit-v2@demo -s "$D/manifest.sig" < "$D/manifest.json"
  ! ssh-keygen -Y verify -f "$BATS_TEST_TMPDIR/as" -I test-signer -n deploy-kit-v2@andere -s "$D/manifest.sig" < "$D/manifest.json"
}
@test "[sign] ohne „ja“ keine Signatur" {
  "$MAN" demo v1.2.3 "$COMMIT" "$D/app.tar.gz" > "$D/manifest.json"
  for a in nein j JA ''; do
    run bash -c "echo '$a' | '$SIGN' '$D/manifest.json' '$K/signer'"
    [ "$status" -eq 1 ]
    [ ! -e "$D/manifest.sig" ]
  done
}
@test "[sign] nicht kanonisches oder abgelaufenes Manifest wird nicht signiert" {
  "$MAN" demo v1.2.3 "$COMMIT" "$D/app.tar.gz" | jq . > "$D/manifest.json"
  run bash -c "echo ja | '$SIGN' '$D/manifest.json' '$K/signer'"
  [ "$status" -eq 2 ]; [[ "$output" == *"kanonischer Form"* ]]
  SOURCE_DATE_EPOCH=1700000000 "$MAN" demo v1.2.3 "$COMMIT" "$D/app.tar.gz" > "$D/manifest.json"
  run bash -c "echo ja | '$SIGN' '$D/manifest.json' '$K/signer'"
  [ "$status" -eq 2 ]; [[ "$output" == *"abgelaufen"* ]]
  [ ! -e "$D/manifest.sig" ]
}
