"""Independent XLSX reader gate. Run after the opt-in Dart artifact generator.

python verify_workbook.py /path/to/export-artifacts
Requires openpyxl; uses only synthetic fixture files, never app data.
"""
import hashlib
import json
import sys
from pathlib import Path

import openpyxl


def verify(directory: Path) -> dict:
    workbook = openpyxl.load_workbook(directory / 'budget.xlsx', data_only=False)
    assert workbook.sheetnames == [
        'Summary', 'Accounts', 'Spending', 'Income', 'Transfers',
        'Category Groups', 'Categories', 'Monthly Budgets',
    ]
    assert [workbook['Accounts']['F2'].value, workbook['Accounts']['F3'].value] == [8766, 3234]
    assert workbook['Monthly Budgets']['D2'].value == 'Food'
    assert workbook['Monthly Budgets']['C2'].value == '00000000-0000-4000-8000-000000000101'
    assert workbook['Spending']['L2'].value == '=dangerous()'
    assert workbook['Spending']['L2'].data_type == 's'
    assert workbook['Spending']['M2'].value == 'quote " and\nnewline'
    exact = openpyxl.load_workbook(directory / 'exact.xlsx', data_only=False)
    assert exact['Exact']['A2'].value == '9007199254740991'
    assert exact['Exact']['A2'].data_type == 's'
    assert exact['Exact']['B2'].value == '=1+1'
    assert exact['Exact']['B2'].data_type == 's'
    text = (directory / 'budget.csv.txt').read_text()
    assert '===== spending.csv =====' in text
    assert "'=dangerous()" in text
    return {
        'verdict': 'PASS', 'reader': 'openpyxl', 'version': openpyxl.__version__,
        'checks': ['eight sheets', 'exact minor-unit balances', 'monthly category identity',
                   'literal formula strings', 'quotes and newlines', 'exact large integer', 'CSV section text'],
        'artifact_sha256': {name: hashlib.sha256((directory / name).read_bytes()).hexdigest()
                            for name in ['budget.xlsx', 'exact.xlsx', 'budget.csv.txt']},
    }


if __name__ == '__main__':
    target = Path(sys.argv[1])
    result = verify(target)
    (target / 'reader-result.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result))
