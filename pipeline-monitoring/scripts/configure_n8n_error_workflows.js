// Run inside the n8n container after importing the error-audit workflow.
// It attaches the audit workflow to the three active operational workflows.
const sqlite3 = require('/usr/local/lib/node_modules/n8n/node_modules/.pnpm/sqlite3@5.1.7/node_modules/sqlite3');

const errorWorkflow = process.argv[2];
const targets = ['retail-dbt-incidents', 'retail-email-alerts', 'retail-github-alerts'];
if (!errorWorkflow) throw new Error('Pass the error workflow ID.');

const db = new sqlite3.Database('/home/node/.n8n/database.sqlite');
db.serialize(() => {
  db.all(`SELECT id, settings FROM workflow_entity WHERE id IN (${targets.map(() => '?').join(',')})`, targets, (readError, rows) => {
    if (readError) throw readError;
    if (rows.length !== targets.length) throw new Error('One or more target workflows are missing.');
    const statement = db.prepare("UPDATE workflow_entity SET settings=?, updatedAt=STRFTIME('%Y-%m-%d %H:%M:%f', 'NOW'), versionCounter=versionCounter+1 WHERE id=?");
    for (const row of rows) {
      const settings = JSON.parse(row.settings || '{}');
      settings.errorWorkflow = errorWorkflow;
      statement.run(JSON.stringify(settings), row.id);
    }
    statement.finalize((writeError) => {
      if (writeError) throw writeError;
      db.all(`SELECT id, json_extract(settings, '$.errorWorkflow') AS error_workflow FROM workflow_entity WHERE id IN (${targets.map(() => '?').join(',')}) ORDER BY id`, targets, (verifyError, updated) => {
        if (verifyError) throw verifyError;
        console.log(JSON.stringify(updated));
        db.close();
      });
    });
  });
});
