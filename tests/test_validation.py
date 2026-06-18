"""Unit tests for invoice validation logic."""
import pytest

from src.jobs.invoice_handler import _validate_row, validate_rows


VALID_ROW = {
    "invoice_id": "INV-000001",
    "invoice_date": "2026-01-15",
    "customer_id": "CUSTOMER001",
    "amount": "150.00",
}


class TestValidateRow:
    def test_valid_row_passes(self):
        ok, reason = _validate_row(VALID_ROW, 1)
        assert ok is True
        assert reason == ""

    def test_missing_invoice_id_fails(self):
        row = {**VALID_ROW, "invoice_id": ""}
        ok, reason = _validate_row(row, 1)
        assert ok is False
        assert "invoice_id" in reason

    def test_null_invoice_id_fails(self):
        row = {**VALID_ROW, "invoice_id": None}
        ok, reason = _validate_row(row, 1)
        assert ok is False

    def test_invalid_date_format_fails(self):
        row = {**VALID_ROW, "invoice_date": "15/01/2026"}
        ok, reason = _validate_row(row, 1)
        assert ok is False
        assert "invoice_date" in reason

    def test_non_date_string_fails(self):
        row = {**VALID_ROW, "invoice_date": "not-a-date"}
        ok, reason = _validate_row(row, 1)
        assert ok is False

    def test_missing_customer_id_fails(self):
        row = {**VALID_ROW, "customer_id": ""}
        ok, reason = _validate_row(row, 1)
        assert ok is False
        assert "customer_id" in reason

    def test_zero_amount_fails(self):
        row = {**VALID_ROW, "amount": "0.00"}
        ok, reason = _validate_row(row, 1)
        assert ok is False
        assert "amount" in reason

    def test_negative_amount_fails(self):
        row = {**VALID_ROW, "amount": "-10.50"}
        ok, reason = _validate_row(row, 1)
        assert ok is False

    def test_non_numeric_amount_fails(self):
        row = {**VALID_ROW, "amount": "abc"}
        ok, reason = _validate_row(row, 1)
        assert ok is False

    def test_multiple_errors_combined(self):
        row = {"invoice_id": "", "invoice_date": "bad", "customer_id": "", "amount": "-1"}
        ok, reason = _validate_row(row, 1)
        assert ok is False
        assert "invoice_id" in reason
        assert "invoice_date" in reason
        assert "customer_id" in reason
        assert "amount" in reason


class TestValidateRows:
    def test_all_valid(self):
        rows = [VALID_ROW, {**VALID_ROW, "invoice_id": "INV-000002"}]
        result = validate_rows(rows)
        assert len(result.valid) == 2
        assert len(result.invalid) == 0

    def test_all_invalid(self):
        rows = [{**VALID_ROW, "invoice_id": ""}]
        result = validate_rows(rows)
        assert len(result.valid) == 0
        assert len(result.invalid) == 1
        assert "rejection_reason" in result.invalid[0]

    def test_mixed_split(self):
        rows = [
            VALID_ROW,
            {**VALID_ROW, "invoice_id": "", "customer_id": "CUSTOMER002"},
            {**VALID_ROW, "invoice_id": "INV-000003"},
        ]
        result = validate_rows(rows)
        assert len(result.valid) == 2
        assert len(result.invalid) == 1

    def test_empty_input(self):
        result = validate_rows([])
        assert result.valid == []
        assert result.invalid == []

    def test_rejection_reason_appended(self):
        rows = [{**VALID_ROW, "amount": "-5.00"}]
        result = validate_rows(rows)
        assert result.invalid[0]["rejection_reason"] != ""
        assert "amount" in result.invalid[0]["rejection_reason"]
