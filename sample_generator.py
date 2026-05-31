import os
import random
import datetime
import hashlib
import psycopg2
import psycopg2.extras

# Конфигурация подключения (измени под свои параметры)
DB_SETTINGS = {
    "host": "localhost",
    "database": "postgres",
    "user": "postgres",
    "password": "lucy1809",
    "port": 5432
}

def get_connection():
    return psycopg2.connect(**DB_SETTINGS)

def generate_data():
    print("=== STARTING DATA GENERATION (100K ROWS) ===")
    
    conn = get_connection()
    conn.autocommit = False # Работаем в транзакциях для скорости
    cur = conn.cursor()
    
    try:
        # 1. Генерируем исторические курсы валют на последние 40 дней
        print("Generating exchange rates...")
        start_date = datetime.date.today() - datetime.timedelta(days=40)
        rates_data = []
        for i in range(41):
            current_date = start_date + datetime.timedelta(days=i)
            # Небольшие флуктуации курсов
            rates_data.append(('EUR', round(random.uniform(1.07, 1.10), 4), current_date))
            rates_data.append(('UAH', round(random.uniform(0.024, 0.026), 6), current_date))
        
        psycopg2.extras.execute_values(
            cur, 
            "INSERT INTO exchange_rates (currency, rate_to_usd, effective_date) VALUES %s ON CONFLICT DO NOTHING", 
            rates_data
        )
        
        # 2. Генерируем 2 000 клиентов
        print("Generating 2,000 customers...")
        countries = ['UA', 'US', 'DE', 'PL', 'IT', 'CY', 'KY'] # Включая высокорисковые
        first_names = ['John', 'Alex', 'Tim', 'Dmitry', 'Elena', 'Anna', 'Tom', 'Michael', 'Jane']
        last_names = ['Doe', 'Smith', 'Maksimov', 'Petrenko', 'Taylor', 'Brown', 'Walker', 'Ivanov']
        
        customers_data = []
        for i in range(1, 2001):
            fn = random.choice(first_names)
            ln = random.choice(last_names)
            email = f"{fn.lower()}.{ln.lower()}.{i}@example.com"
            birth_date = datetime.date(random.randint(1970, 2005), random.randint(1, 12), random.randint(1, 28))
            country = random.choice(countries)
            customers_data.append((fn, ln, email, birth_date, country))
            
        psycopg2.extras.execute_values(
            cur,
            "INSERT INTO customers (first_name, last_name, email, birth_date, country_code) VALUES %s",
            customers_data
        )
        
        # Получаем сгенерированные ID клиентов для связей
        cur.execute("SELECT customer_id, country_code FROM customers")
        customers = cur.fetchall() # список кортежей (id, country_code)
        
        # 3. Генерируем счета и карты (по 1 счету и 1 карте на клиента)
        print("Generating accounts and cards...")
        currencies = ['UAH', 'USD', 'EUR']
        accounts_data = []
        
        for cust in customers:
            acc_num = f"ACC{1000000000 + cust[0]}"
            # Даем огромный баланс, чтобы триггер списания не падал по CHECK констрейнту
            balance = round(random.uniform(5000000.00, 20000000.00), 2)
            currency = random.choice(currencies)
            accounts_data.append((cust[0], acc_num, currency, balance))
            
        psycopg2.extras.execute_values(
            cur,
            "INSERT INTO accounts (customer_id, account_number, currency, balance) VALUES %s",
            accounts_data
        )
        
        cur.execute("SELECT account_id FROM accounts")
        account_ids = [row[0] for row in cur.fetchall()]
        
        cards_data = []
        for acc_id in account_ids:
            raw_card = f"411111{random.randint(1000000000, 9999999999)}"
            card_hash = hashlib.sha256(raw_card.encode()).hexdigest()[:30] # укороченный хэш для теста
            card_type = random.choice(['VISA_CLASSIC', 'MASTERCARD_GOLD', 'VISA_INFINITE'])
            exp_date = datetime.date(2028, 12, 31)
            cards_data.append((acc_id, card_hash, card_type, exp_date))
            
        psycopg2.extras.execute_values(
            cur,
            "INSERT INTO cards (account_id, card_number_hash, card_type, expiration_date) VALUES %s",
            cards_data
        )
        
        # Нам нужны связки account_id -> card_id для транзакций
        cur.execute("SELECT account_id, card_id FROM cards")
        account_to_card = dict(cur.fetchall())
        
        # 4. Самое главное: Генерируем 100 000 транзакций чанками
        print("Generating 100,000 transactions...")
        mcc_categories = ['Supermarkets', 'Gas_Stations', 'Crypto_Exchange', 'Online_Gaming', 'Electronics']
        merchant_countries = ['UA', 'US', 'DE', 'PL', 'IT', 'CY', 'KY', 'BS']
        
        total_transactions = 100000
        batch_size = 10000
        tx_batch = []
        
        # Временное окно: последние 30 дней
        base_time = datetime.datetime.now()
        
        for i in range(1, total_transactions + 1):
            acc_id = random.choice(account_ids)
            card_id = account_to_card[acc_id]
            amount = round(random.uniform(10.00, 6000.00), 2) # Бывают и крупные суммы > 5000
            currency = random.choice(currencies)
            mcc = random.choice(mcc_categories)
            m_country = random.choice(merchant_countries)
            
            # Рандомизируем время (имитируем и ночные транзакции)
            tx_time = base_time - datetime.timedelta(
                days=random.randint(0, 30),
                hours=random.randint(0, 23),
                minutes=random.randint(0, 59)
            )
            
            # По умолчанию ставим PENDING, наши триггеры сами все пересчитают!
            tx_batch.append((acc_id, card_id, amount, currency, mcc, m_country, 'PENDING', tx_time))
            
            # Записываем пачками по 10к строк для оптимизации памяти
            if i % batch_size == 0:
                psycopg2.extras.execute_values(
                    cur,
                    """INSERT INTO transactions 
                       (account_id, card_id, amount, currency, merchant_category, merchant_country, status, transaction_at) 
                       VALUES %s""",
                    tx_batch
                )
                tx_batch = []
                print(f"Inserted {i} / {total_transactions} transactions...")
        
        # Фиксируем все изменения в базе
        conn.commit()
        print("=== DATABASE POPULATION SUCCESSFUL ===")
        
    except Exception as e:
        conn.rollback()
        print(f"!!! CRITICAL ERROR, TRANSACTION ROLLED BACK: {e}")
    finally:
        cur.close()
        conn.close()

if __name__ == "__main__":
    generate_data()