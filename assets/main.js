import '@fortawesome/fontawesome-free/css/brands.css';
import '@fortawesome/fontawesome-free/css/fontawesome.css';
import '@fortawesome/fontawesome-free/css/regular.css';
import '@fortawesome/fontawesome-free/css/solid.css';
import 'bootstrap/dist/css/bootstrap.css';
import './css/app.css';
import StatusApp from './vue/StatusApp.vue';
import {createApp} from 'vue';

const el = document.getElementById('status');
createApp(StatusApp, {config: JSON.parse(el.dataset.config)}).mount(el);
