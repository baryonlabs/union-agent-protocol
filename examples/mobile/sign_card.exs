# Sign a Mobile App Card as one of its domains (spec §3.2), for the hands-on
# guide (docs/hands-on/README.md) and local testing.
#
#   mix run examples/mobile/sign_card.exs CARD.json SIGNED.json --sites DIR [--host HOST]
#
# Creates (or reuses) a P-256 key for HOST (default: the card's first
# domain), signs the card as did:web:HOST, and writes the site files the
# gateway reads with `dev_gateway.exs --sites DIR`:
#
#   DIR/HOST/.well-known/did.json         the signing key (assertionMethod)
#   DIR/HOST/.well-known/assetlinks.json  vouches for an Android card's app
#   DIR/.keys/HOST.key                    the private key (development only)
#
# A real site publishes did.json and assetlinks.json at https://HOST and
# keeps the private key elsewhere.

alias Uapg.Mobile.{CardSignature, Proof}

{opts, [card_file, out_file]} =
  OptionParser.parse!(System.argv(), strict: [sites: :string, host: :string])

sites = opts[:sites] || raise "--sites DIR is required"
card = card_file |> File.read!() |> JSON.decode!() |> Map.delete("signature")
host = opts[:host] || hd(card["domains"] || raise("the card has no domains"))
signer = "did:web:" <> host
kid = signer <> "#card-1"

key_file = Path.join([sites, ".keys", host <> ".key"])

key =
  if File.exists?(key_file) do
    key_file |> File.read!() |> :erlang.binary_to_term()
  else
    k = Proof.generate(:p256)
    File.mkdir_p!(Path.dirname(key_file))
    File.write!(key_file, :erlang.term_to_binary(k))
    File.chmod!(key_file, 0o600)
    k
  end

wk = Path.join([sites, host, ".well-known"])
File.mkdir_p!(wk)
File.write!(Path.join(wk, "did.json"), JSON.encode!(CardSignature.did_document(signer, kid, key)))

case card["app"] do
  %{"platform" => "android", "id" => package} = app ->
    links = [
      %{
        "relation" => ["delegate_permission/common.handle_all_urls"],
        "target" => %{
          "namespace" => "android_app",
          "package_name" => package,
          "sha256_cert_fingerprints" => app["signingCertSha256"] || []
        }
      }
    ]

    File.write!(Path.join(wk, "assetlinks.json"), JSON.encode!(links))

  _ ->
    :ok
end

signed = CardSignature.sign(card, signer, kid, key)
File.write!(out_file, JSON.encode!(signed))
IO.puts("signed #{card_file} as #{signer} -> #{out_file}")
IO.puts("site files in #{wk}")
