SELECT fixture_id, category, score
FROM dbo.connection_fixture
WHERE score >= @minimum
ORDER BY fixture_id;
