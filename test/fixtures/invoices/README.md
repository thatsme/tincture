# Invoice XML, one file per profile

One invoice in every Factur-X profile but EN 16931, which `examples/facturx.exs`
writes, and in XRechnung 3.0. The companies and numbers are invented.
`scripts/facturx_check.exs` attaches each one to a PDF and validates the result
with Mustang.

`minimum.xml` and `basic_wl.xml` leave out what those profiles do not hold.
`xrechnung.xml` adds what Germany's rules require: a buyer reference, a seller
contact, electronic addresses and the business process.
