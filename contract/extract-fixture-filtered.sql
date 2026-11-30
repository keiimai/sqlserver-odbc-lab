SELECT fixture_id, category, score
FROM dbo.connection_fixture
WHERE score >= ?
ORDER BY fixture_id;
