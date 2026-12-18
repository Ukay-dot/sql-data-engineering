from bankdw.db import split_batches


def test_splits_on_go_lines_only():
    script = "CREATE TABLE a (x INT);\nGO\nSELECT 'GO' AS go_text;\n  go  \n\nGO\n"
    assert split_batches(script) == ["CREATE TABLE a (x INT);", "SELECT 'GO' AS go_text;"]
