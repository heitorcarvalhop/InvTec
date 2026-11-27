import EmbeddedPostgres from 'embedded-postgres';
const pg = new EmbeddedPostgres({ databaseDir: './data', user: 'postgres', password: 'pw', port: 54329, persistent: false });
await pg.initialise(); await pg.start();
console.log('READY');
setInterval(()=>{}, 1<<30);
