# One test CA root key for the whole run (Uapg.Test.AttestFixtures), set
# before async tests start so they cannot race to create it.
:persistent_term.put(
  {Uapg.Test.AttestFixtures, :root},
  :public_key.generate_key({:namedCurve, :secp256r1})
)

ExUnit.start()
