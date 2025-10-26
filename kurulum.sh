# ==============================================================================
# PROJE KURULUM PROMPTU: NIHAI VERSİYON v2.3 (Otomatik Anahtar, Font, Sürüm Sabitleme)
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. YAPILANDIRMA VE GÜVENLİK AYARLARI
# ------------------------------------------------------------------------------
# OTOMATİK SECRET KEY ÜRETİMİ (GÜVENLİ)
MY_SECRET_KEY=$(openssl rand -hex 32)
# LÜTFEN SADECE BU ŞİFREYİ GÜNCELLEYİN!
ADMIN_PASSWORD="menupass"
APP_USER="menu"
APP_DIR="/home/$APP_USER/menu_site"
SERVICE_NAME="menu_app"
FONT_DIR="$APP_DIR/static/fonts" # Proje içine font indirme
FONT_FILE="$FONT_DIR/DejaVuSans.ttf"
FONT_URL="https://github.com/dejavu-fonts/dejavu-fonts/raw/master/ttf/DejaVuSans.ttf" # Güvenilir kaynak

echo "### 1. Kullanıcı Yetkilerini Ayarlama ve Temel Paket Kurulumu..."

# 'menu' kullanıcısına sudo yetkisi ver
if ! id -nG "$APP_USER" | grep -qw "sudo"; then
    usermod -aG sudo $APP_USER
    echo "'$APP_USER' kullanıcısı 'sudo' grubuna eklendi."
fi

# 'menu' kullanıcısının ana dizinini oluştur ve izinlerini ayarla
if [ ! -d "/home/$APP_USER" ]; then
    mkdir -p "/home/$APP_USER"
    chown $APP_USER:$APP_USER "/home/$APP_USER"
    chmod 750 "/home/$APP_USER"
    echo "'/home/$APP_USER' dizini oluşturuldu ve izinleri ayarlandı."
fi

# Sistem güncelleme
apt update
apt upgrade -y

# Gerekli paketler (Font indirmek için curl eklendi)
apt install -y python3 python3-pip python3-venv nginx libz-dev libjpeg-dev curl ttf-dejavu-core

# ------------------------------------------------------------------------------
# 2. PROJE DİZİNİ VE SANAL ORTAM KURULUMU (menu kullanıcısı olarak)
# ------------------------------------------------------------------------------
echo "### 2. Proje Ortamını Hazırlama ($APP_USER olarak)..."

# Uygulama kullanıcısına geçiş yap
su - $APP_USER << EOS

# Proje dizinini oluştur ve içine gir
mkdir -p "$APP_DIR"
cd "$APP_DIR" || exit 1

echo "   > Python Sanal Ortam Kurulumu..."
python3 -m venv venv
source venv/bin/activate

# Gerekli Python kütüphanelerini SABİTLENMİŞ sürümlerle kur
pip install "Flask<3" "SQLAlchemy<2.0" Gunicorn Pillow ReportLab

# Statik, upload ve font klasörlerini oluştur
mkdir -p "$APP_DIR/static/uploads"
mkdir -p "$FONT_DIR"

# Fontu kontrol et ve gerekirse indir
if [ ! -f "$FONT_FILE" ]; then
    echo "   > DejaVuSans.ttf fontu indiriliyor..."
    curl -Ls "$FONT_URL" -o "$FONT_FILE"
    if [ $? -ne 0 ]; then
        echo "   > Uyarı: Font indirilemedi. PDF'te Türkçe karakter sorunları olabilir."
    else
        echo "   > Font başarıyla indirildi: $FONT_FILE"
    fi
else
    echo "   > DejaVuSans.ttf fontu zaten mevcut."
fi

# İzinleri ayarla
chmod -R 755 "$APP_DIR"
chmod -R 775 "$APP_DIR/static/uploads"

# ------------------------------------------------------------------------------
# 3. PYTHON UYGULAMA KODUNU (app.py) OLUŞTURMA (Font yolu güncellendi)
# ------------------------------------------------------------------------------
echo "   > app.py dosyasını oluşturma..."
cat <<EOF > app.py
import os
import sys
from flask import Flask, render_template, request, redirect, url_for, session, flash, send_file
from flask_sqlalchemy import SQLAlchemy
from datetime import datetime, timedelta
from sqlalchemy.exc import IntegrityError
from werkzeug.utils import secure_filename
from PIL import Image
from reportlab.lib.pagesizes import A4
from reportlab.pdfgen import canvas
from reportlab.lib.units import inch
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
import io

# --- Font Yolunu Dinamik Olarak Ayarla ---
PDF_FONT = 'Helvetica' # Varsayılan
FONT_DIR_IN_APP = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'static', 'fonts')
FONT_FILE_IN_APP = os.path.join(FONT_DIR_IN_APP, 'DejaVuSans.ttf')
SYSTEM_FONT_PATH = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"

FONT_PATH_TO_USE = None
if os.path.exists(FONT_FILE_IN_APP):
    FONT_PATH_TO_USE = FONT_FILE_IN_APP
elif os.path.exists(SYSTEM_FONT_PATH):
    FONT_PATH_TO_USE = SYSTEM_FONT_PATH

if FONT_PATH_TO_USE:
    try:
        pdfmetrics.registerFont(TTFont('Turkish', FONT_PATH_TO_USE))
        PDF_FONT = 'Turkish'
        print(f"PDF için Türkçe font başarıyla yüklendi: {FONT_PATH_TO_USE}")
    except Exception as e:
        print(f"Uyarı: PDF için Türkçe font ({FONT_PATH_TO_USE}) yüklenemedi. Hata: {e}. Standart font kullanılıyor.")
else:
     print(f"Uyarı: PDF için Türkçe font (DejaVuSans.ttf) bulunamadı (ne sistemde ne de projede). Standart font kullanılıyor.")


# --- Yapılandırma ---
app = Flask(__name__)
app.config['SQLALCHEMY_DATABASE_URI'] = 'sqlite:///menu.db'
app.config['SECRET_KEY'] = '$MY_SECRET_KEY' # Script tarafından otomatik üretilen anahtar
app.config['UPLOAD_FOLDER'] = os.path.join(app.root_path, 'static', 'uploads')
app.config['MAX_CONTENT_LENGTH'] = 5 * 1024 * 1024
ALLOWED_EXTENSIONS = {'png', 'jpg', 'jpeg', 'gif', 'webp'}

db = SQLAlchemy(app)

# --- Yardımcı Fonksiyonlar ---
def allowed_file(filename):
    return '.' in filename and filename.rsplit('.', 1)[1].lower() in ALLOWED_EXTENSIONS

def optimize_image(image_path, max_size=(800, 800)):
    try:
        with Image.open(image_path) as img:
            if img.mode in ('RGBA', 'LA', 'P'):
                background = Image.new('RGB', img.size, (255, 255, 255))
                if img.mode == 'P':
                    img = img.convert('RGBA')
                background.paste(img, mask=img.split()[-1] if img.mode == 'RGBA' else None)
                img = background

            img.thumbnail(max_size, Image.Resampling.LANCZOS)
            img.save(image_path, 'JPEG', quality=85, optimize=True)
            # print(f"Resim optimize edildi: {image_path}") # İsteğe bağlı loglama
    except Exception as e:
        print(f"Resim optimize hatası ({image_path}): {e}")

# --- Veritabanı Modelleri ---
class Settings(db.Model):
    id = db.Column(db.Integer, primary_key=True)
    key = db.Column(db.String(50), unique=True, nullable=False)
    value = db.Column(db.String(50), default='True')

class FoodItem(db.Model):
    id = db.Column(db.Integer, primary_key=True)
    name = db.Column(db.String(100), nullable=False)
    content = db.Column(db.Text, nullable=True)
    calories = db.Column(db.Integer, nullable=True)
    image_url = db.Column(db.String(255), nullable=True)
    detail_level = db.Column(db.String(20), default='name_only')

class MenuItem(db.Model):
    id = db.Column(db.Integer, primary_key=True)
    menu_date = db.Column(db.Date, nullable=False)
    menu_title = db.Column(db.String(50), nullable=False)
    food_item_id = db.Column(db.Integer, db.ForeignKey('food_item.id'), nullable=False)
    food_item = db.relationship('FoodItem', backref=db.backref('menu_items', lazy=True))
    __table_args__ = (db.UniqueConstraint('menu_date', 'menu_title', 'food_item_id', name='_menu_item_uc'),)

# --- Uygulama Başlatma / DB Oluşturma ---
with app.app_context():
    try:
        db.create_all()
        titles = ['kahvalti', 'oglen', 'aksam', 'gece', 'sahur', 'diyet']
        for title in titles:
            if not Settings.query.filter_by(key=f'{title}_aktif').first():
                db.session.add(Settings(key=f'{title}_aktif', value='True'))
        db.session.commit()
    except Exception as e:
        print(f"Veritabanı başlatma hatası: {e}")
        db.session.rollback()

# --- Admin ve Giriş Fonksiyonları ---
ADMIN_USERNAME = 'admin'
ADMIN_PASSWORD = '$ADMIN_PASSWORD' # Script tarafından ayarlanacak

@app.before_request
def check_session_timeout():
    if 'logged_in' in session and 'login_time' in session:
        login_time = session['login_time']
        now = datetime.now()

        if isinstance(login_time, datetime):
            if login_time.tzinfo is not None and login_time.tzinfo.utcoffset(login_time) is not None:
                login_time = login_time.replace(tzinfo=None)

            if now.tzinfo is not None and now.tzinfo.utcoffset(now) is not None:
                now = now.replace(tzinfo=None)

            if (now - login_time).total_seconds() > 3600:
                session.pop('logged_in', None)
                session.pop('login_time', None)
                flash('Oturumunuz zaman aşımına uğradı.', 'info')
                if request.endpoint != 'admin_login':
                    return redirect(url_for('admin_login'))
        else:
            session.pop('logged_in', None)
            session.pop('login_time', None)


@app.route('/admin/login', methods=['GET', 'POST'])
def admin_login():
    if request.method == 'POST':
        if request.form['username'] == ADMIN_USERNAME and request.form['password'] == ADMIN_PASSWORD:
            session['logged_in'] = True
            session['login_time'] = datetime.now()
            flash('Başarıyla giriş yapıldı!', 'success')
            return redirect(url_for('admin_dashboard'))
        else:
            flash('Kullanıcı adı veya şifre hatalı!', 'danger')
    return render_template('admin_login.html')

def login_required(f):
    def wrap(*args, **kwargs):
        if 'logged_in' in session and session['logged_in']:
            return f(*args, **kwargs)
        else:
            flash('Bu sayfaya erişim için giriş yapmalısınız.', 'warning')
            return redirect(url_for('admin_login'))
    wrap.__name__ = f.__name__
    return wrap

@app.route('/admin/logout')
def admin_logout():
    session.pop('logged_in', None)
    session.pop('login_time', None)
    flash('Çıkış yapıldı.', 'success')
    return redirect(url_for('admin_login'))

# --- Rota Yardımcı Fonksiyonu: Haftalık Veri Çekme ---
def get_menu_data(start_date, end_date):
    """Belirtilen tarih aralığındaki menü verilerini çeker."""
    all_settings = Settings.query.all()
    active_titles = [s.key.replace('_aktif', '') for s in all_settings if s.key.endswith('_aktif') and s.value == 'True']

    date_range = [start_date + timedelta(days=i) for i in range((end_date - start_date).days + 1)]

    menu_data = {}
    is_empty = True

    for date in date_range:
        menu_data[date] = {}
        for title in active_titles:
            menu_items = MenuItem.query.filter_by(menu_date=date, menu_title=title).all()
            if menu_items:
                is_empty = False
            menu_data[date][title] = [item.food_item for item in menu_items]

    return active_titles, menu_data, is_empty

# --- Rotalar ---
@app.route('/')
@app.route('/<date_str>')
def index(date_str=None):

    date_str_from_query = request.args.get('date_str')
    view_type = request.args.get('view', 'daily')

    if date_str_from_query:
        final_date_str = date_str_from_query
    elif date_str:
        final_date_str = date_str
    else:
        final_date_str = None

    try:
        if final_date_str:
            target_date = datetime.strptime(final_date_str, '%Y-%m-%d').date()
        else:
            target_date = datetime.today().date()
    except ValueError:
        target_date = datetime.today().date()


    if view_type == 'weekly':
        start_of_week = target_date - timedelta(days=target_date.weekday())
        end_of_week = start_of_week + timedelta(days=6)
        active_titles, menu_data_weekly, is_menu_empty = get_menu_data(start_of_week, end_of_week)

        return render_template('index.html',
                               menu_data_weekly=menu_data_weekly,
                               start_date=start_of_week,
                               end_date=end_of_week,
                               active_titles=active_titles,
                               is_menu_empty=is_menu_empty,
                               view_type='weekly',
                               target_date=target_date)

    else: # Günlük görünüm
        active_titles, menu_data_daily, is_menu_empty = get_menu_data(target_date, target_date)
        menu_data = menu_data_daily.get(target_date, {})

        return render_template('index.html',
                               menu_data=menu_data,
                               target_date=target_date,
                               active_titles=active_titles,
                               is_menu_empty=is_menu_empty,
                               view_type='daily')


# --- PDF İNDİRME ROTASI ---
@app.route('/menu/pdf/<date_str>/<view_type>')
def generate_menu_pdf(date_str, view_type):
    try:
        start_date_pdf = datetime.strptime(date_str, '%Y-%m-%d').date()
    except ValueError:
        return "Geçersiz tarih formatı", 400

    if view_type == 'weekly':
        start_of_week = start_date_pdf - timedelta(days=start_date_pdf.weekday())
        end_date = start_of_week + timedelta(days=6)
        active_titles, menu_data_all, is_menu_empty = get_menu_data(start_of_week, end_date)
        file_name = f"Haftalik_Menu_{start_of_week.strftime('%d%m%Y')}.pdf"
    else: # daily
        end_date = start_date_pdf
        active_titles, menu_data_all, is_menu_empty = get_menu_data(start_date_pdf, end_date)
        file_name = f"Gunluk_Menu_{start_date_pdf.strftime('%d%m%Y')}.pdf"

    if is_menu_empty:
        return "Seçilen tarih aralığı için menü bulunamadı.", 404

    buffer = io.BytesIO()
    c = canvas.Canvas(buffer, pagesize=A4)
    width, height = A4
    margin = 0.5 * inch
    y = height - margin

    c.setFont(PDF_FONT, 16)
    c.drawString(margin, y, "Yemek Menüsü")
    y -= 0.3 * inch

    if view_type == 'weekly':
        c.setFont(PDF_FONT, 12)
        c.drawString(margin, y, f"Tarih Aralığı: {start_of_week.strftime('%d.%m.%Y')} - {end_date.strftime('%d.%m.%Y')}")
        y -= 0.5 * inch

        for date, menu_data_day in menu_data_all.items():
            if y < margin + 0.5*inch:
                c.showPage()
                y = height - margin
                c.setFont(PDF_FONT, 16)
                c.drawString(margin, y, "Yemek Menüsü (Devam)")
                y -= 0.3 * inch
                c.setFont(PDF_FONT, 12)
                c.drawString(margin, y, f"Tarih Aralığı: {start_of_week.strftime('%d.%m.%Y')} - {end_date.strftime('%d.%m.%Y')}")
                y -= 0.5 * inch

            c.setFont(PDF_FONT, 10)
            c.drawString(margin, y, f"--- {date.strftime('%d.%m.%Y')} ({['Pazartesi', 'Salı', 'Çarşamba', 'Perşembe', 'Cuma', 'Cumartesi', 'Pazar'][date.weekday()]}) ---")
            y -= 0.2 * inch

            for title in active_titles:
                food_list = menu_data_day.get(title, [])
                if food_list:
                    title_name = {'kahvalti': 'KAHVALTI', 'oglen': 'ÖĞLEN', 'aksam': 'AKŞAM', 'gece': 'GECE', 'sahur': 'SAHUR', 'diyet': 'DİYET'}.get(title, title.upper())

                    line = f"{title_name}: "
                    food_names = []
                    for food in food_list:
                        if food.detail_level == 'full' and food.calories:
                            food_names.append(f"{food.name} ({food.calories} kcal)")
                        else:
                            food_names.append(food.name)

                    line += "; ".join(food_names)

                    if y < margin:
                        c.showPage()
                        y = height - margin
                        c.setFont(PDF_FONT, 10)

                    c.drawString(margin, y, line)
                    y -= 0.2 * inch
            y -= 0.1 * inch

    else:
        c.setFont(PDF_FONT, 12)
        c.drawString(margin, y, f"Tarih: {start_date_pdf.strftime('%d.%m.%Y')}")
        y -= 0.5 * inch

        menu_data_day = menu_data_all.get(start_date_pdf, {})
        for title in active_titles:
            food_list = menu_data_day.get(title, [])
            if food_list:
                title_name = {'kahvalti': 'KAHVALTI', 'oglen': 'ÖĞLEN', 'aksam': 'AKŞAM', 'gece': 'GECE', 'sahur': 'SAHUR', 'diyet': 'DİYET'}.get(title, title.upper())
                c.setFont(PDF_FONT, 12)
                c.drawString(margin, y, title_name)
                y -= 0.2 * inch

                c.setFont(PDF_FONT, 10)
                for food in food_list:
                    line = f"- {food.name}"
                    if food.detail_level == 'full':
                        if food.content:
                            line += f" (İçerik: {food.content})"
                        if food.calories:
                            line += f" ({food.calories} kcal)"

                    if y < margin:
                        c.showPage()
                        y = height - margin
                        c.setFont(PDF_FONT, 10)

                    c.drawString(margin + 0.2 * inch, y, line)
                    y -= 0.15 * inch
                y -= 0.2 * inch

    c.save()
    buffer.seek(0)

    return send_file(buffer,
                     as_attachment=True,
                     mimetype='application/pdf',
                     download_name=file_name)


# --- Diğer Admin Rotaları ---
@app.route('/admin')
@login_required
def admin_dashboard():
    food_items = FoodItem.query.all()
    settings = Settings.query.all()
    return render_template('admin_dashboard.html', food_items=food_items, settings=settings)

@app.route('/admin/food/add', methods=['GET', 'POST'])
@login_required
def admin_add_food():
    if request.method == 'POST':
        name = request.form.get('name')
        content = request.form.get('content')
        calories = request.form.get('calories')
        detail_level = request.form.get('detail_level')

        image_url = None
        if 'food_image' in request.files:
            file = request.files['food_image']
            if file and file.filename and allowed_file(file.filename):
                timestamp = datetime.now().strftime('%Y%m%d_%H%M%S')
                original_filename = secure_filename(file.filename)
                filename = f"{timestamp}_{original_filename}"
                filepath = os.path.join(app.config['UPLOAD_FOLDER'], filename)

                file.save(filepath)
                optimize_image(filepath)

                image_url = f"/static/uploads/{filename}"

        new_food = FoodItem(
            name=name,
            content=content,
            calories=int(calories) if calories else None,
            image_url=image_url,
            detail_level=detail_level
        )
        try:
            db.session.add(new_food)
            db.session.commit()
            flash(f'{name} başarıyla eklendi.', 'success')
        except IntegrityError:
            db.session.rollback()
            flash('Hata: Kayıt sırasında bir veritabanı hatası oluştu.', 'danger')

        return redirect(url_for('admin_dashboard'))

    return render_template('admin_food_form.html', food=None)

@app.route('/admin/food/edit/<int:food_id>', methods=['GET', 'POST'])
@login_required
def admin_edit_food(food_id):
    food = FoodItem.query.get_or_404(food_id)
    if request.method == 'POST':
        food.name = request.form.get('name')
        food.content = request.form.get('content')
        food.calories = int(request.form.get('calories')) if request.form.get('calories') else None
        food.detail_level = request.form.get('detail_level')

        if 'food_image' in request.files:
            file = request.files['food_image']
            if file and file.filename and allowed_file(file.filename):
                if food.image_url:
                    old_image_path = os.path.join(app.root_path, food.image_url.lstrip('/'))
                    if os.path.exists(old_image_path):
                        try:
                            os.remove(old_image_path)
                        except Exception as e:
                            print(f"Eski resim silinemedi: {e}")

                timestamp = datetime.now().strftime('%Y%m%d_%H%M%S')
                original_filename = secure_filename(file.filename)
                filename = f"{timestamp}_{original_filename}"
                filepath = os.path.join(app.config['UPLOAD_FOLDER'], filename)

                file.save(filepath)
                optimize_image(filepath)

                food.image_url = f"/static/uploads/{filename}"

        if request.form.get('delete_image') == 'on' and food.image_url:
            old_image_path = os.path.join(app.root_path, food.image_url.lstrip('/'))
            if os.path.exists(old_image_path):
                try:
                    os.remove(old_image_path)
                except Exception as e:
                    print(f"Resim silinemedi: {e}")
            food.image_url = None

        try:
            db.session.commit()
            flash(f'{food.name} başarıyla güncellendi.', 'success')
        except IntegrityError:
            db.session.rollback()
            flash('Hata: Güncelleme sırasında bir veritabanı hatası oluştu.', 'danger')

        return redirect(url_for('admin_dashboard'))

    return render_template('admin_food_form.html', food=food)

@app.route('/admin/food/delete/<int:food_id>')
@login_required
def admin_delete_food(food_id):
    food = FoodItem.query.get_or_404(food_id)

    if food.image_url:
        image_path = os.path.join(app.root_path, food.image_url.lstrip('/'))
        if os.path.exists(image_path):
            try:
                os.remove(image_path)
            except Exception as e:
                print(f"Resim silinemedi: {e}")

    try:
        MenuItem.query.filter_by(food_item_id=food_id).delete()
        db.session.delete(food)
        db.session.commit()
        flash(f'{food.name} ve tüm menü atamaları silindi.', 'success')
    except Exception as e:
        db.session.rollback()
        flash(f'Hata: Yemek silinirken bir sorun oluştu. Detay: {e}', 'danger')

    return redirect(url_for('admin_dashboard'))

@app.route('/admin/settings/titles', methods=['GET', 'POST'])
@login_required
def admin_manage_titles():
    if request.method == 'POST':
        all_titles = ['kahvalti', 'oglen', 'aksam', 'gece', 'sahur', 'diyet']
        for title in all_titles:
            key = f'{title}_aktif'
            setting = Settings.query.filter_by(key=key).first()
            if setting:
                setting.value = 'True' if request.form.get(title) == 'on' else 'False'

        try:
            db.session.commit()
            flash('Menü başlıkları başarıyla güncellendi.', 'success')
        except Exception:
            db.session.rollback()
            flash('Hata: Başlık ayarları güncellenemedi.', 'danger')

        return redirect(url_for('admin_dashboard'))

    settings = Settings.query.all()
    return render_template('admin_settings.html', settings=settings)

@app.route('/admin/schedule', methods=['GET', 'POST'])
@login_required
def admin_schedule_menu():
    active_titles = [s.key.replace('_aktif', '') for s in Settings.query.all() if s.value == 'True']
    food_items = FoodItem.query.all()

    current_date = request.args.get('date_str', datetime.today().strftime('%Y-%m-%d'))

    if request.method == 'POST':
        menu_date_str = request.form.get('menu_date')
        try:
            menu_date = datetime.strptime(menu_date_str, '%Y-%m-%d').date()
        except ValueError:
            flash('Hata: Geçersiz tarih formatı.', 'danger')
            return redirect(url_for('admin_schedule_menu'))

        try:
            MenuItem.query.filter_by(menu_date=menu_date).delete()

            for title in active_titles:
                selected_foods = request.form.getlist(f'menu_{title}')

                for food_id in selected_foods:
                    if food_id and int(food_id) > 0:
                        new_item = MenuItem(
                            menu_date=menu_date,
                            menu_title=title,
                            food_item_id=int(food_id)
                        )
                        db.session.add(new_item)

            db.session.commit()
            flash(f'{menu_date_str} tarihi için menü başarıyla güncellendi.', 'success')
        except Exception:
            db.session.rollback()
            flash('Hata: Menü planlama sırasında bir hata oluştu.', 'danger')

        return redirect(url_for('admin_schedule_menu', date_str=menu_date_str))

    try:
        selected_date = datetime.strptime(current_date, '%Y-%m-%d').date()
    except ValueError:
        selected_date = datetime.today().date()

    current_menu = MenuItem.query.filter_by(menu_date=selected_date).all()

    scheduled_menu = {}
    for item in current_menu:
        if item.menu_title not in scheduled_menu:
            scheduled_menu[item.menu_title] = []
        scheduled_menu[item.menu_title].append(item.food_item_id)

    return render_template('admin_schedule.html',
        active_titles=active_titles,
        food_items=food_items,
        current_date=current_date,
        scheduled_menu=scheduled_menu
    )

if __name__ == '__main__':
    app.run(debug=True)
EOF

# ------------------------------------------------------------------------------
# 4. HTML ŞABLONLARINI OLUŞTURMA (Tamamı Dahil)
# ------------------------------------------------------------------------------
echo "   > HTML Şablonlarını Oluşturma..."

# index.html
cat <<'EOF' > "$APP_DIR/templates/index.html"
<!DOCTYPE html>
<html lang="tr">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Günlük/Haftalık Yemek Menüsü</title>
    <style>
        body { font-family: Arial, sans-serif; margin: 20px; }
        #date_select { padding: 10px 15px; font-size: 18px; border: 2px solid #007bff; border-radius: 5px; cursor: pointer; margin-left: 10px; }
        #date_select:hover { border-color: #0056b3; }
        .controls { display: flex; justify-content: space-between; align-items: center; margin-bottom: 20px; flex-wrap: wrap; }
        .view-toggle button { padding: 8px 15px; border: 1px solid #007bff; background: white; cursor: pointer; border-radius: 4px; }
        .view-toggle button.active { background-color: #007bff; color: white; }
        .food-compact-line { display: flex; justify-content: space-between; align-items: flex-start; border-bottom: 1px dashed #eee; padding-bottom: 5px; margin-bottom: 5px; }
        .food-name { font-weight: bold; flex-grow: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        .food-details { margin-left: 10px; white-space: nowrap; font-style: italic; color: #555; font-size: 0.9em; flex-shrink: 0; }
        .menu-container { border: 1px solid #ccc; padding: 15px; margin-bottom: 20px; }
        .menu-title { padding: 10px; margin-top: 0; font-weight: bold; }
        .food-item { border-left: 3px solid #007bff; padding-left: 10px; margin-bottom: 10px; }
        .food-image { max-width: 200px; max-height: 200px; border-radius: 8px; margin-top: 8px; box-shadow: 0 2px 4px rgba(0,0,0,0.1); object-fit: cover; }
        .calories { color: #dc3545; font-weight: bold; }
        .weekly-day { border: 1px solid #ddd; padding: 10px; margin-bottom: 15px; border-radius: 4px; }
        .weekly-day h3 { background-color: #f0f0f0; padding: 5px; margin: -10px -10px 10px -10px; border-radius: 4px 4px 0 0; }
        .kahvalti-title { background-color: #fce8d5; color: #a0522d; }
        .oglen-title { background-color: #d1f7d1; color: #3c763d; }
        .aksam-title { background-color: #d9e9f9; color: #31708f; }
        .gece-title { background-color: #e5d9f9; color: #60507a; }
        .sahur-title { background-color: #f7fcd1; color: #8a6d3b; }
        .diyet-title { background-color: #f9d9e5; color: #8f3152; }
        @media (max-width: 600px) {
            body { margin: 5px; font-size: 13px; }
            h1 { font-size: 18px; margin-top: 10px; }
            h2.menu-title { font-size: 15px; padding: 7px; }
            .controls { flex-direction: column; align-items: stretch; }
            .view-toggle { margin-top: 10px; display: flex; }
            .view-toggle button { flex: 1; }
            .food-item { border-left: 2px solid #007bff; }
            .food-item h3 { font-size: 14px; margin-top: 5px; margin-bottom: 5px; }
            .menu-container { padding: 8px; }
            #date_select { padding: 7px 8px; font-size: 14px; width: 100%; box-sizing: border-box; margin-left: 0; margin-top: 8px; }
            .food-name, .food-details { font-size: 1em; }
            .food-image { max-width: 150px; max-height: 150px; }
        }
    </style>
</head>
<body>

    <div class="controls">
        <div class="date-controls" style="display: flex; align-items: center; flex-wrap: wrap;">
            <h1>
                {% if view_type == 'weekly' %}
                    Haftalık Menü: {{ start_date.strftime('%d.%m') }} - {{ end_date.strftime('%d.%m.%Y') }}
                {% else %}
                    Menü Tarihi: {{ target_date.strftime('%d.%m.%Y') }}
                {% endif %}
            </h1>

            <form action="/" method="GET" style="margin-left: 10px;">
                <input type="hidden" name="view" value="{{ view_type }}">
                <label for="date_select">Tarih Seçin:</label>
                <input type="date" id="date_select" name="date_str" value="{% if view_type == 'weekly' %}{{ target_date.strftime('%Y-%m-%d') }}{% else %}{{ target_date.strftime('%Y-%m-%d') }}{% endif %}" onchange="this.form.submit()">
            </form>

            <a href="{{ url_for('generate_menu_pdf', date_str=start_date.strftime('%Y-%m-%d') if view_type == 'weekly' else target_date.strftime('%Y-%m-%d'), view_type=view_type) }}"
               style="margin-left: 20px; padding: 10px 15px; background-color: #dc3545; color: white; text-decoration: none; border-radius: 4px; font-size: 16px;">
               PDF İndir
            </a>
        </div>

        <div class="view-toggle">
            <a href="{{ url_for('index', date_str=target_date.strftime('%Y-%m-%d'), view='daily') }}">
                <button type="button" class="{% if view_type == 'daily' %}active{% endif %}">Günlük</button>
            </a>
            <a href="{{ url_for('index', date_str=target_date.strftime('%Y-%m-%d'), view='weekly') }}">
                <button type="button" class="{% if view_type == 'weekly' %}active{% endif %}" style="margin-left: -1px;">Haftalık</button>
            </a>
        </div>
    </div>

    <hr>

    {% if view_type == 'weekly' %}
        {% set day_names = ['Pazartesi', 'Salı', 'Çarşamba', 'Perşembe', 'Cuma', 'Cumartesi', 'Pazar'] %}

        {% for date, menu_data_day in menu_data_weekly.items() %}
            <div class="weekly-day">
                <h3>{{ date.strftime('%d.%m.%Y') }} - {{ day_names[date.weekday()] }}</h3>

                {% set day_has_menu = false %}

                {% for title in active_titles %}
                    {% set menu_list = menu_data_day.get(title, []) %}
                    {% if menu_list %}
                        {% set day_has_menu = true %}
                        <div class="menu-container">
                             <h4 class="menu-title {{ title }}-title" style="font-size: 1em;">
                                {% if title == 'kahvalti' %}Kahvaltı
                                {% elif title == 'oglen' %}Öğlen
                                {% elif title == 'aksam' %}Akşam
                                {% elif title == 'gece' %}Gece
                                {% elif title == 'sahur' %}Sahur
                                {% elif title == 'diyet' %}Diyet
                                {% else %}{{ title.capitalize() }}
                                {% endif %}
                            </h4>
                            {% for food in menu_list %}
                                <p style="margin: 3px 0; font-size: 0.9em;">
                                    - {{ food.name }}
                                    {% if food.detail_level == 'full' and food.calories %}({{ food.calories }} kcal){% endif %}
                                </p>
                            {% endfor %}
                        </div>
                    {% endif %}
                {% endfor %}

                {% if not day_has_menu %}
                    <p style="color: #888;">Bu gün için menü planlanmamıştır.</p>
                {% endif %}
            </div>
        {% endfor %}

    {% else %}

        {% for title in active_titles %}
            {% set title_key = title %}
            {% if menu_data[title_key] %}
                <div class="menu-container">
                    <h2 class="menu-title {{ title_key }}-title">
                        {% if title_key == 'kahvalti' %}Kahvaltı Menüsü
                        {% elif title_key == 'oglen' %}Öğlen Menüsü
                        {% elif title_key == 'aksam' %}Akşam Menüsü
                        {% elif title_key == 'gece' %}Gece Menüsü
                        {% elif title_key == 'sahur' %}Sahur Menüsü
                        {% elif title_key == 'diyet' %}Diyet Menüsü
                        {% else %}{{ title_key.capitalize() }} Menüsü
                        {% endif %}
                    </h2>

                    {% for food in menu_data[title_key] %}
                        <div class="food-item">

                            {% if food.detail_level == 'full' %}
                                <div class="food-compact-line">
                                    <div class="food-name">{{ food.name }}</div>
                                    <div class="food-details">
                                        {% if food.calories %}{{ food.calories }} kcal{% endif %}
                                    </div>
                                </div>

                                <p style="font-size: 0.85em; color: #777; margin-top: 2px;">
                                    İçerik: {{ food.content or "Bilgi yok" }}
                                </p>

                                {% if food.image_url %}
                                    <img src="{{ food.image_url }}" alt="{{ food.name }}" class="food-image">
                                {% endif %}

                            {% else %}
                                <p style="font-weight: bold; margin: 5px 0;">- {{ food.name }}</p>
                            {% endif %}
                        </div>
                    {% endfor %}
                </div>
            {% endif %}
        {% endfor %}
    {% endif %}

    {% if not active_titles or is_menu_empty %}
        <p style="margin-top: 30px; font-size: 1.2em; color: #dc3545;">Bu tarihte aktif bir menü bulunmamaktadır.</p>
    {% endif %}

</body>
</html>
EOF

# admin_base.html
cat <<'EOF' > "$APP_DIR/templates/admin_base.html"
<!DOCTYPE html>
<html lang="tr">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>{% block title %}Admin Paneli{% endblock %}</title>
    <style>
        body { font-family: Arial, sans-serif; margin: 0; padding: 0; background-color: #f4f4f9; }
        .header { background-color: #333; color: white; padding: 15px; text-align: center; }
        .nav a { color: white; margin: 0 15px; text-decoration: none; }
        .content { padding: 20px; }
        .flash { padding: 10px; margin-bottom: 15px; border-radius: 4px; }
        .success { background-color: #d4edda; color: #155724; border: 1px solid #c3e6cb; }
        .danger { background-color: #f8d7da; color: #721c24; border: 1px solid #f5c6cb; }
        .warning { background-color: #fff3cd; color: #856404; border: 1px solid #ffeeba; }
        .info { background-color: #d1ecf1; color: #0c5460; border: 1px solid #bee5eb; }
        table { width: 100%; border-collapse: collapse; margin-top: 15px; }
        th, td { border: 1px solid #ddd; padding: 8px; text-align: left; }
        .food-thumbnail { max-width: 60px; max-height: 60px; border-radius: 4px; object-fit: cover; }
        @media (max-width: 600px) {
            .nav { display: flex; flex-direction: column; align-items: center; }
            .nav a { margin: 5px 0; border-bottom: 1px solid #555; width: 80%; padding-bottom: 5px; }
            .content { padding: 10px; }
            th, td { font-size: 12px; }
            table { display: block; overflow-x: auto; white-space: nowrap; }
        }
    </style>
</head>
<body>
    <div class="header">
        <h1>Yemek Menüsü Yönetim Sistemi</h1>
        <div class="nav">
            <a href="{{ url_for('admin_dashboard') }}">Anasayfa</a> |
            <a href="{{ url_for('admin_add_food') }}">Yemek Ekle</a> |
            <a href="{{ url_for('admin_manage_titles') }}">Başlık Yönetimi</a> |
            <a href="{{ url_for('admin_schedule_menu') }}">Menü Planla</a> |
            <a href="{{ url_for('admin_logout') }}">Çıkış Yap</a>
        </div>
    </div>
    <div class="content">
        {% with messages = get_flashed_messages(with_categories=true) %}
            {% if messages %}
                {% for category, message in messages %}
                    <div class="flash {{ category }}">{{ message }}</div>
                {% endfor %}
            {% endif %}
        {% endwith %}
        {% block content %}{% endblock %}
    </div>
</body>
</html>
EOF

# admin_login.html
cat <<'EOF' > "$APP_DIR/templates/admin_login.html"
<!DOCTYPE html>
<html lang="tr">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Admin Girişi</title>
    <style>
        body { font-family: Arial, sans-serif; background-color: #f4f4f9; display: flex; justify-content: center; align-items: center; height: 100vh; margin: 0; }
        .login-box { background: white; padding: 30px; border-radius: 8px; box-shadow: 0 2px 10px rgba(0,0,0,0.1); width: 300px; }
        h1 { text-align: center; color: #333; }
        input[type="text"], input[type="password"] { width: 100%; padding: 10px; margin: 10px 0; border: 1px solid #ddd; border-radius: 4px; box-sizing: border-box; }
        input[type="submit"] { width: 100%; padding: 10px; background-color: #007bff; color: white; border: none; border-radius: 4px; cursor: pointer; font-size: 16px; }
        input[type="submit"]:hover { background-color: #0056b3; }
        .flash { padding: 10px; margin-bottom: 15px; border-radius: 4px; text-align: center; }
        .danger { background-color: #f8d7da; color: #721c24; }
        .success { background-color: #d4edda; color: #155724; }
        .info { background-color: #d1ecf1; color: #0c5460; }
    </style>
</head>
<body>
    <div class="login-box">
        <h1>Admin Girişi</h1>
        {% with messages = get_flashed_messages(with_categories=true) %}
            {% if messages %}
                {% for category, message in messages %}
                    <div class="flash {{ category }}">{{ message }}</div>
                {% endfor %}
            {% endif %}
        {% endwith %}
        <form method="POST">
            <input type="text" id="username" name="username" placeholder="Kullanıcı Adı" required>
            <input type="password" id="password" name="password" placeholder="Şifre" required>
            <input type="submit" value="Giriş Yap">
        </form>
    </div>
</body>
</html>
EOF

# admin_dashboard.html
cat <<'EOF' > "$APP_DIR/templates/admin_dashboard.html"
{% extends "admin_base.html" %}

{% block content %}
<h2>Yönetim Paneli</h2>

<h3>Kayıtlı Yemekler</h3>
<table>
    <thead>
        <tr>
            <th>ID</th>
            <th>Resim</th>
            <th>Yemek Adı</th>
            <th>İçerik</th>
            <th>Kalori</th>
            <th>Detay Seviyesi</th>
            <th>İşlemler</th>
        </tr>
    </thead>
    <tbody>
        {% for food in food_items %}
        <tr>
            <td>{{ food.id }}</td>
            <td>
                {% if food.image_url %}
                    <img src="{{ food.image_url }}" alt="{{ food.name }}" class="food-thumbnail">
                {% else %}
                    <span style="color: #999;">Resim yok</span>
                {% endif %}
            </td>
            <td>{{ food.name }}</td>
            <td>{{ food.content[:50] }}{% if food.content and food.content|length > 50 %}...{% endif %}</td>
            <td>{{ food.calories if food.calories else '-' }}</td>
            <td>{{ 'Tam Detay' if food.detail_level == 'full' else 'Sadece İsim' }}</td>
            <td>
                <a href="{{ url_for('admin_edit_food', food_id=food.id) }}">Düzenle</a> |
                <a href="{{ url_for('admin_delete_food', food_id=food.id) }}" onclick="return confirm('Silmek istediğinize emin misiniz?')">Sil</a>
            </td>
        </tr>
        {% endfor %}
    </tbody>
</table>

<h3>Menü Başlıkları Durumu</h3>
<table>
    <thead>
        <tr>
            <th>Başlık</th>
            <th>Durum</th>
        </tr>
    </thead>
    <tbody>
        {% for setting in settings %}
        <tr>
            <td>
                {% set key = setting.key.replace('_aktif', '') %}
                {% if key == 'kahvalti' %}Kahvaltı
                {% elif key == 'oglen' %}Öğlen
                {% elif key == 'aksam' %}Akşam
                {% elif key == 'gece' %}Gece
                {% elif key == 'sahur' %}Sahur
                {% elif key == 'diyet' %}Diyet
                {% else %}{{ key.capitalize() }}
                {% endif %}
            </td>
            <td>{{ 'Aktif' if setting.value == 'True' else 'Pasif' }}</td>
        </tr>
        {% endfor %}
    </tbody>
</table>
{% endblock %}
EOF

# admin_food_form.html
cat <<'EOF' > "$APP_DIR/templates/admin_food_form.html"
{% extends "admin_base.html" %}

{% block content %}
<h2>{% if food %}Yemek Düzenle{% else %}Yeni Yemek Ekle{% endif %}</h2>

<form method="POST" enctype="multipart/form-data" style="max-width: 600px;">
    <div style="margin-bottom: 15px;">
        <label for="name">Yemek Adı:</label><br>
        <input type="text" id="name" name="name" value="{{ food.name if food else '' }}" required style="width: 100%; padding: 8px; border: 1px solid #ddd; border-radius: 4px;">
    </div>

    <div style="margin-bottom: 15px;">
        <label for="content">İçerik:</label><br>
        <textarea id="content" name="content" rows="4" style="width: 100%; padding: 8px; border: 1px solid #ddd; border-radius: 4px;">{{ food.content if food else '' }}</textarea>
    </div>

    <div style="margin-bottom: 15px;">
        <label for="calories">Kalori:</label><br>
        <input type="number" id="calories" name="calories" value="{{ food.calories if food and food.calories else '' }}" style="width: 100%; padding: 8px; border: 1px solid #ddd; border-radius: 4px;">
    </div>

    <div style="margin-bottom: 15px;">
        <label for="detail_level">Detay Seviyesi:</label><br>
        <select id="detail_level" name="detail_level" style="width: 100%; padding: 8px; border: 1px solid #ddd; border-radius: 4px;">
            <option value="name_only" {% if food and food.detail_level == 'name_only' %}selected{% endif %}>Sadece İsim</option>
            <option value="full" {% if not food or food.detail_level == 'full' %}selected{% endif %}>Tam Detay (İsim+İçerik+Kalori)</option>
        </select>
    </div>

    <div style="margin-bottom: 15px; padding: 15px; background-color: #f8f9fa; border-radius: 4px;">
        <label for="food_image" style="font-weight: bold;">Yemek Resmi:</label><br>

        {% if food and food.image_url %}
            <div style="margin: 10px 0;">
                <img src="{{ food.image_url }}" alt="{{ food.name }}" style="max-width: 200px; max-height: 200px; border-radius: 8px; object-fit: cover; box-shadow: 0 2px 4px rgba(0,0,0,0.1);">
                <div style="margin-top: 10px;">
                    <label>
                        <input type="checkbox" name="delete_image" value="on">
                        Mevcut resmi sil
                    </label>
                </div>
            </div>
        {% endif %}

        <input type="file" id="food_image" name="food_image" accept="image/png,image/jpeg,image/jpg,image/gif,image/webp" style="margin-top: 10px;">
        <p style="font-size: 12px; color: #666; margin-top: 5px;">
            Desteklenen formatlar: PNG, JPG, JPEG, GIF, WEBP (Maks. 5MB). Yüklenen resimler otomatik optimize edilir.
        </p>
    </div>

    <div style="margin-top: 20px;">
        <input type="submit" value="{% if food %}Güncelle{% else %}Ekle{% endif %}" style="padding: 10px 20px; background-color: #28a745; color: white; border: none; border-radius: 4px; cursor: pointer; font-size: 16px;">
        <a href="{{ url_for('admin_dashboard') }}" style="margin-left: 10px; padding: 10px 20px; background-color: #6c757d; color: white; text-decoration: none; border-radius: 4px; display: inline-block;">İptal</a>
    </div>
</form>
{% endblock %}
EOF

# admin_settings.html
cat <<'EOF' > "$APP_DIR/templates/admin_settings.html"
{% extends "admin_base.html" %}

{% block content %}
<h2>Menü Başlıklarını Yönet</h2>

<form method="POST" style="max-width: 600px;">
    <p>Aktif olmasını istediğiniz menü başlıklarını seçin:</p>

    {% set titles = ['kahvalti', 'oglen', 'aksam', 'gece', 'sahur', 'diyet'] %}
    {% set title_names = {'kahvalti': 'Kahvaltı', 'oglen': 'Öğlen', 'aksam': 'Akşam', 'gece': 'Gece', 'sahur': 'Sahur', 'diyet': 'Diyet'} %}

    {% for title in titles %}
        {% set setting = settings|selectattr('key', 'equalto', title ~ '_aktif')|first %}
        <div style="margin-bottom: 10px;">
            <label>
                <input type="checkbox" name="{{ title }}" {% if setting and setting.value == 'True' %}checked{% endif %}>
                {{ title_names[title] }}
            </label>
        </div>
    {% endfor %}

    <div style="margin-top: 20px;">
        <input type="submit" value="Kaydet" style="padding: 10px 20px; background-color: #007bff; color: white; border: none; border-radius: 4px; cursor: pointer;">
        <a href="{{ url_for('admin_dashboard') }}" style="margin-left: 10px; padding: 10px 20px; background-color: #6c757d; color: white; text-decoration: none; border-radius: 4px; display: inline-block;">İptal</a>
    </div>
</form>
{% endblock %}
EOF

# admin_schedule.html
cat <<'EOF' > "$APP_DIR/templates/admin_schedule.html"
{% extends "admin_base.html" %}

{% block content %}
<h2>Menü Planlama</h2>

<form method="GET" style="margin-bottom: 20px;">
    <label for="date_str">Tarih Seçin:</label>
    <input type="date" id="date_str" name="date_str" value="{{ current_date }}" onchange="this.form.submit()" style="padding: 8px; border: 1px solid #ddd; border-radius: 4px;">
</form>

<form method="POST">
    <input type="hidden" name="menu_date" value="{{ current_date }}">

    {% for title in active_titles %}
        {% set title_names = {'kahvalti': 'Kahvaltı', 'oglen': 'Öğlen', 'aksam': 'Akşam', 'gece': 'Gece', 'sahur': 'Sahur', 'diyet': 'Diyet'} %}

        <div style="margin-bottom: 25px; padding: 15px; background-color: #f8f9fa; border-radius: 4px;">
            <h3>{{ title_names.get(title, title.capitalize()) }}</h3>

            <div style="display: grid; grid-template-columns: repeat(auto-fill, minmax(250px, 1fr)); gap: 10px;">
                {% for food in food_items %}
                    <label style="display: flex; align-items: center; padding: 8px; background: white; border-radius: 4px; cursor: pointer;">
                        <input type="checkbox"
                               name="menu_{{ title }}"
                               value="{{ food.id }}"
                               {% if food.id in scheduled_menu.get(title, []) %}checked{% endif %}
                               style="margin-right: 8px;">
                        <span style="flex: 1;">{{ food.name }}</span>
                        {% if food.image_url %}
                            <img src="{{ food.image_url }}" alt="{{ food.name }}" style="width: 30px; height: 30px; object-fit: cover; border-radius: 4px; margin-left: 8px;">
                        {% endif %}
                    </label>
                {% endfor %}
            </div>
        </div>
    {% endfor %}

    <div style="margin-top: 20px;">
        <input type="submit" value="Menüyü Kaydet" style="padding: 12px 24px; background-color: #28a745; color: white; border: none; border-radius: 4px; cursor: pointer; font-size: 16px;">
        <a href="{{ url_for('admin_dashboard') }}" style="margin-left: 10px; padding: 12px 24px; background-color: #6c757d; color: white; text-decoration: none; border-radius: 4px; display: inline-block;">İptal</a>
    </div>
</form>
{% endblock %}
EOF

EOS
# 'su - menu' bloğu bitti

# ------------------------------------------------------------------------------
# 5. GUNICORN VE NGINX SERVİSİNİ YAPILANDIRMA (Root Yetkisi Gereklidir)
# ------------------------------------------------------------------------------
echo "### 5. Servisleri Yapılandırma..."

# Systemd Servisi Oluşturma
cat <<EOL > /etc/systemd/system/$SERVICE_NAME.service
[Unit]
Description=Yemek Menusu Flask Uygulamasi
After=network.target

[Service]
User=$APP_USER
Group=$(id -gn $APP_USER) # Grup adını dinamik al
WorkingDirectory=$APP_DIR
ExecStart=$APP_DIR/venv/bin/gunicorn -w 4 -b 127.0.0.1:8000 app:app
Restart=always
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOL

# Nginx Konfigürasyonu Oluşturma
cat <<EOL > /etc/nginx/sites-available/menumenu
server {
    listen 80;
    server_name _;

    client_max_body_size 5M;

    location / {
        proxy_pass http://127.0.0.1:8000;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }

    location /static {
        alias $APP_DIR/static;
        expires 30d;
        add_header Cache-Control "public, immutable";
    }
}
EOL

# Nginx'i Etkinleştirme ve Başlatma
rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/menumenu /etc/nginx/sites-enabled/

# ------------------------------------------------------------------------------
# 6. SERVİSLERİ BAŞLATMA VE KONTROL
# ------------------------------------------------------------------------------
echo "### 6. Servisleri Başlatma..."
systemctl daemon-reload
systemctl enable $SERVICE_NAME
systemctl restart $SERVICE_NAME

nginx -t && systemctl restart nginx

echo "================================================================"
echo "KURULUM BAŞARILI! (v2.3 - Otomatik Anahtar, Font, Sürüm Sabitleme)"
echo "Uygulamanız $SERVICE_NAME servisi olarak çalışıyor."
echo ""
echo "ERİŞİM: VM'nizin IP adresi"
echo "Admin Girişi: /admin/login"
echo "Kullanıcı Adı: admin"
echo "Şifre: $ADMIN_PASSWORD"
echo ""
echo "Not: PDF fontu bulunamazsa projeye otomatik indirildi: $FONT_FILE"
echo "================================================================"
