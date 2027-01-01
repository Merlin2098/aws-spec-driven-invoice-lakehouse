"""The local demo must keep producing the results shown in README.md."""
from scripts import demo


def test_demo_shows_every_layer(capsys):
    demo.run(demo.DEFAULT_CSV)
    out = capsys.readouterr().out

    assert "3 válidas, 2 rechazadas" in out
    assert "amount -50.00 is not greater than zero" in out
    assert "ACME-CORP   | 2026-06       | 2             | 2000.00      | 1840.00" in out
    assert "GLOBEX      | 2026-06       | 1             | 800.00       | 736.00" in out
    assert "skipped (already_processed)" in out


def test_demo_stops_without_valid_rows(capsys, tmp_path):
    csv_path = tmp_path / "bad.csv"
    csv_path.write_text("invoice_id,invoice_date,customer_id,amount\nINV-1,,,\n", encoding="utf-8")
    demo.run(csv_path)
    assert "Sin filas válidas" in capsys.readouterr().out
